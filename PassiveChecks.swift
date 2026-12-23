import Foundation
import SQLite3

enum PassiveChecks {
    struct Failure:Error,CustomStringConvertible {let description:String}
    static func run() throws {
        let fm=FileManager.default
        let base=fm.temporaryDirectory.appendingPathComponent("passive-dashboard-tests-"+UUID().uuidString,isDirectory:true)
        defer{try? fm.removeItem(at:base)}
        let root=base.appendingPathComponent("Projects"), alpha=root.appendingPathComponent("alpha-farm"), empty=root.appendingPathComponent("empty-project"), outside=base.appendingPathComponent("outside")
        func mkdir(_ u:URL)throws{try fm.createDirectory(at:u,withIntermediateDirectories:true)}
        func put(_ value:String,_ u:URL)throws{try Data(value.utf8).write(to:u)}
        func check(_ test:Bool,_ message:String)throws{if !test{throw Failure(description:message)}}
        let previewMinimum=CGSize(width:360,height:300),previewContainer=CGSize(width:1200,height:900)
        let initialPreview=PreviewSizing.bounded(CGSize(width:850,height:850),minimum:previewMinimum,in:previewContainer)
        try check(initialPreview==CGSize(width:850,height:850),"default preview size preserved where it fits")
        try check(PreviewSizing.resized(from:initialPreview,translation:CGSize(width:80,height:-100),minimum:previewMinimum,in:previewContainer)==CGSize(width:1010,height:650),"centred resize follows corner translation")
        try check(PreviewSizing.resized(from:initialPreview,translation:CGSize(width:-1000,height:-1000),minimum:previewMinimum,in:previewContainer)==previewMinimum,"resize respects minimum")
        try check(PreviewSizing.resized(from:initialPreview,translation:CGSize(width:1000,height:1000),minimum:previewMinimum,in:previewContainer)==CGSize(width:1174,height:874),"resize respects available window")
        try check(PreviewSizing.bounded(CGSize(width:1100,height:850),minimum:previewMinimum,in:CGSize(width:260,height:210))==CGSize(width:234,height:184),"preview fits even below preferred minimum")
        try mkdir(alpha);try mkdir(empty);try mkdir(outside);try mkdir(root.appendingPathComponent(".hidden"))
        let status=alpha.appendingPathComponent("STATUS.md"), history=alpha.appendingPathComponent("HISTORY.md")
        try put("# Current\n\n## Next decision\n\nFirst task.",status)
        try put("Historical evidence.",history)
        try put("private external data",outside.appendingPathComponent("BRIEF.md"))
        try fm.createSymbolicLink(at:alpha.appendingPathComponent("BRIEF.md"),withDestinationURL:outside.appendingPathComponent("BRIEF.md"))
        try fm.createSymbolicLink(at:root.appendingPathComponent("external-project"),withDestinationURL:outside)
        let bundle=alpha.appendingPathComponent("Builds/Main.app")
        try mkdir(bundle.appendingPathComponent("Contents/MacOS"));try mkdir(alpha.appendingPathComponent("Builds/Previous/Old.app"))
        let versionPlist=bundle.appendingPathComponent("Contents/Info.plist")
        let executable=bundle.appendingPathComponent("Contents/MacOS/game")
        let plist=try PropertyListSerialization.data(fromPropertyList:["CFBundleShortVersionString":"1.2","CFBundleVersion":"7","CFBundleExecutable":"game"],format:.binary,options:0)
        try plist.write(to:versionPlist);try put("fake executable",executable)
        try mkdir(alpha.appendingPathComponent("Previews/Recent"));try mkdir(alpha.appendingPathComponent("Previews/Rollback"))
        try put("image",alpha.appendingPathComponent("Previews/Recent/one.png"));try put("image2",alpha.appendingPathComponent("Previews/Recent/two.jpg"));try put("clip",alpha.appendingPathComponent("Previews/Recent/play.mp4"));try put("old",alpha.appendingPathComponent("Previews/Rollback/old.png"))
        let initial=ProjectScanner.scan(root)
        try check(initial.count==2,"discover visible folders; exclude symlinks and hidden")
        guard let first=initial.first(where:{$0.root.lastPathComponent==alpha.lastPathComponent}) else{throw Failure(description:"missing project: \(alpha.resolvingSymlinksInPath().path) vs \(initial.map(\.id))")}
        try check(first.documents.count==2,"document metadata and symlink rejection")
        try check(first.summary=="First task.","read explicit next section")
        try check(first.builds.map(\.name)==["Main.app"],"current app only; rollback excluded")
        try check(first.media.count==3,"discover media but not rollback")
        let build=first.builds[0]
        try check(build.build?.version=="1.2" && build.build?.number=="7","read build metadata")
        try check(ProjectScanner.buildSize(build,under:first.root)==Int64(plist.count+"fake executable".utf8.count),"logical app bundle size")
        let entries=RecentFile.entries(initial)
        try check(entries.count==6 && Set(entries.map(\.id)).count==6,"timeline includes docs, build and media once")
        try check(zip(entries,entries.dropFirst()).allSatisfy{$0.file.modified >= $1.file.modified},"timeline newest first")
        // Portable discovery: a temporary Codex-format database, never the user's actual data.
        let registryFolder=base.appendingPathComponent("codex-fixture")
        let remote=base.appendingPathComponent("External Work")
        let custom=base.appendingPathComponent("Custom Folder")
        try mkdir(registryFolder);try mkdir(remote);try mkdir(custom)
        try put("External notes",remote.appendingPathComponent("STATUS.md"))
        let database=registryFolder.appendingPathComponent("state_9.sqlite")
        var db:OpaquePointer?
        try check(sqlite3_open(database.path,&db)==SQLITE_OK,"fixture registry created")
        guard let db else{throw Failure(description:"fixture database unavailable")}
        func sql(_ text:String)throws {try check(sqlite3_exec(db,text,nil,nil,nil)==SQLITE_OK,"fixture SQL")}
        func quote(_ text:String)->String {"'"+text.replacingOccurrences(of:"'",with:"''")+"'"}
        try sql("CREATE TABLE projects(id TEXT,name TEXT,position INTEGER); CREATE TABLE project_roots(project_id TEXT,position INTEGER,path TEXT);")
        try sql("INSERT INTO projects VALUES('a','Registered Alpha',0),('b','External Workspace',1),('c','Duplicate',2),('d','Missing',3),('e','Symlink',4);")
        try sql("INSERT INTO project_roots VALUES('a',0,"+quote(alpha.path)+"),('b',0,"+quote(remote.path)+"),('c',0,"+quote(remote.path)+"),('d',0,"+quote(base.appendingPathComponent("missing").path)+"),('e',0,"+quote(root.appendingPathComponent("external-project").path)+");")
        sqlite3_close(db)
        try put("not the active registry",registryFolder.appendingPathComponent("state_8.sqlite"))
        try put("not a state file",registryFolder.appendingPathComponent("session.sqlite"))
        try check(CodexProjectRegistry.stateFile(in:registryFolder)?.resolvingSymlinksInPath().path==database.resolvingSymlinksInPath().path,"choose latest numeric registry")
        let raw=try Data(contentsOf:database)
        let registered=CodexProjectRegistry.read(database) ?? []
        try check(registered.count==5 && registered[0].name=="Registered Alpha","read only registered names and paths")
        try check(try Data(contentsOf:database)==raw,"registry is unchanged")
        let found=ProjectDiscovery.discover(container:root,registryDirectory:registryFolder,auto:true,custom:[custom.path,remote.path])
        try check(found.count==4 && Set(found.map{$0.root.path}).count==4,"merge default roots, registered projects and custom folders without duplicates")
        let foundProjects=ProjectScanner.scanLocations(found)
        try check(foundProjects.first{$0.id==first.id}?.name=="Registered Alpha","registered label preserves stable project identity")
        try check(foundProjects.first{$0.name=="External Workspace"}?.summary=="External notes","scan actual external project")
        try check(ProjectDiscovery.discover(container:root,registryDirectory:registryFolder,auto:false,custom:[custom.path]).count==3,"disabled discovery keeps default and custom roots")
        try check(ProjectDiscovery.discover(container:root,registryDirectory:base.appendingPathComponent("no-registry"),auto:true,custom:[custom.path]).count==3,"clean setup fallback")
        try check(CodexProjectRegistry.read(registryFolder.appendingPathComponent("state_8.sqlite"))==nil,"invalid or changed registry schema fails safely")
        try fm.removeItem(at:remote)
        try check(ProjectDiscovery.discover(container:root,registryDirectory:registryFolder,auto:true,custom:[]).count==2,"missing registered folder disappears")
        // Collection sources are explicitly chosen containers, not recursively inferred projects.
        let collectionA=base.appendingPathComponent("Collection A")
        let collectionB=base.appendingPathComponent("Collection B")
        let projectA=collectionA.appendingPathComponent("Project A")
        let projectB=collectionB.appendingPathComponent("Project B")
        let nested=collectionA.appendingPathComponent("Nested collection")
        let nestedProject=nested.appendingPathComponent("Nested project")
        try mkdir(projectA);try mkdir(projectB);try mkdir(nestedProject)
        try mkdir(projectA.appendingPathComponent("Source/Inner project"))
        try mkdir(collectionA.appendingPathComponent(".hidden"))
        try fm.createSymbolicLink(at:collectionA.appendingPathComponent("Alias"),withDestinationURL:projectB)
        try put("Collection project",projectA.appendingPathComponent("STATUS.md"))
        let collectionInputs=[collectionA.path,collectionB.path,nested.path,collectionA.path,root.path,base.appendingPathComponent("Disconnected").path]
        let collections=ProjectDiscovery.collectionRoots(container:root,additional:collectionInputs)
        try check(collections.count==4,"canonical collection roots deduplicated; disconnected skipped")
        let collected=ProjectDiscovery.discover(container:root,registryDirectory:registryFolder,auto:true,custom:[projectA.path],collections:collectionInputs)
        let collectedNames=collected.map{$0.root.lastPathComponent}
        try check(Set(collectedNames)==Set(["alpha-farm","empty-project","Project A","Project B","Nested project"]) && collected.count==5,"multiple collections merge immediate subfolders only; exclude nested container, hidden and symlink")
        let collectionProjects=ProjectScanner.scanLocations(collected)
        try check(collectionProjects.first{$0.name=="Project A"}?.summary=="Collection project","discover project documentation in chosen collection")
        let newFolder=collectionB.appendingPathComponent("New project")
        try mkdir(newFolder)
        try check(ProjectDiscovery.discover(container:root,registryDirectory:registryFolder,auto:false,custom:[],collections:collectionInputs).count==6,"new child appears on next discovery")
        try check(RelevantProjectChange.matches(root:collectionB,path:newFolder.path),"new immediate project triggers collection watcher")
        try check(RelevantProjectChange.matches(root:collectionA,path:projectA.appendingPathComponent("STATUS.md").path),"known document in collection triggers watcher")
        try check(!RelevantProjectChange.matches(root:collectionA,path:projectA.appendingPathComponent("Source/Inner project/source.swift").path),"irrelevant deep source edits ignored")
        try fm.removeItem(at:collectionB)
        try check(ProjectDiscovery.discover(container:root,registryDirectory:registryFolder,auto:false,custom:[],collections:collectionInputs).count==4,"disconnected collection no longer shows children")
        try mkdir(newFolder)
        try check(ProjectDiscovery.discover(container:root,registryDirectory:registryFolder,auto:false,custom:[],collections:collectionInputs).count==5,"reconnected collection rediscovered")
        try check(ProjectDiscovery.discover(container:root,registryDirectory:registryFolder,auto:false,custom:[projectA.path],collections:[]).count==3,"removing collection preserves explicit project elsewhere")
        try check(fm.fileExists(atPath:projectA.path),"removing collection never deletes project directory")
        let suite="studio-dashboard-fixture-"+UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!
        defer{defaults.removePersistentDomain(forName:suite)}
        var prefs=DashboardPreferences.load(defaults)
        try check(prefs.state(build) == .notMarked,"no invented tested state")
        prefs.toggle(first.id);prefs.toggle(first.documents[0].id);prefs.mark(build)
        prefs.save(defaults)
        var reloaded=DashboardPreferences.load(defaults)
        try check(reloaded.favouriteIDs==prefs.favouriteIDs && reloaded.state(build) == .tested,"favourites and review persist")
        try check(reloaded.visits==nil,"legacy preferences remain readable")
        try check(reloaded.theme==nil,"legacy settings follow system appearance")
        try check(reloaded.discoverCodex==nil && reloaded.customProjectPaths==nil && reloaded.projectCollectionPaths==nil,"legacy preferences default to discovery")
        reloaded.discoverCodex=false;reloaded.customProjectPaths=[custom.path];reloaded.projectCollectionPaths=collectionInputs;reloaded.save(defaults)
        let sourcePrefs=DashboardPreferences.load(defaults)
        try check(sourcePrefs.discoverCodex==false && sourcePrefs.customProjectPaths==[custom.path] && sourcePrefs.projectCollectionPaths==collectionInputs && sourcePrefs.favouriteIDs==prefs.favouriteIDs && sourcePrefs.state(build) == .tested,"custom folders persist without losing marks")
        reloaded.theme = .dark;reloaded.save(defaults)
        try check(DashboardPreferences.load(defaults).theme == .dark,"dark theme persists")
        reloaded.theme = .light;reloaded.save(defaults)
        try check(DashboardPreferences.load(defaults).theme == .light,"light theme persists")
        reloaded.theme = .auto;reloaded.save(defaults)
        try check(DashboardPreferences.load(defaults).theme == .auto,"auto theme persists")
        try check(DashboardTheme.light.resolvedDark(systemDark:true)==false,"light overrides dark system")
        try check(DashboardTheme.auto.resolvedDark(systemDark:true)==true,"light to auto returns dark system")
        try check(DashboardTheme.dark.resolvedDark(systemDark:false)==true,"dark overrides light system")
        try check(DashboardTheme.auto.resolvedDark(systemDark:false)==false,"dark to auto returns light system")


        reloaded.initializeVisits(initial)
        try check(reloaded.changes(in:first)==0 && reloaded.changeList(in:first).isEmpty,"initialize existing projects without false unread badge")
        try check(reloaded.reviewQueue(entries).isEmpty,"tested build excluded from review queue")
        reloaded.save(defaults)
        try check(DashboardPreferences.load(defaults).changes(in:first)==0,"visit snapshot persists")

        try put("new executable content",executable)
        try fm.setAttributes([.modificationDate:Date().addingTimeInterval(2)],ofItemAtPath:executable.path)
        let revised=ProjectScanner.scan(root).first{$0.id==first.id}!.builds[0]
        try check(revised.build?.version==build.build?.version && reloaded.state(revised) == .changed,"same-version rebuild invalidates review")
        let revisedProject=ProjectScanner.scan(root).first{$0.id==first.id}!
        try check(reloaded.changes(in:revisedProject)==1,"badge detects updated build even with same version")
        try check(reloaded.reviewQueue(RecentFile.entries([revisedProject])).first?.file==revised,"changed build enters review queue")
        try put("new media",alpha.appendingPathComponent("Previews/Recent/extra.png"))
        let more=ProjectScanner.scan(root).first{$0.id==first.id}!
        try check(reloaded.changes(in:more)==2,"badge counts added media and rebuilt app")
        let changes=reloaded.changeList(in:more)
        try check(changes.count==reloaded.changes(in:more),"change list matches badge count")
        try check(changes.first(where:{$0.entry.file.name=="extra.png"})?.kind == .new,"new media identified by path")
        try check(changes.first(where:{$0.entry.file.name=="Main.app"})?.kind == .updated,"same-version rebuild identified as updated")
        try check(zip(changes,changes.dropFirst()).allSatisfy{$0.entry.file.modified >= $1.entry.file.modified},"changed files newest first")
        try check(reloaded.changeList(in:more)==changes,"reading list does not acknowledge changes")
        reloaded.save(defaults)
        try check(DashboardPreferences.load(defaults).changeList(in:more)==changes,"unacknowledged list survives relaunch")
        try check(DashboardPreferences().changeList(in:more).count==ProjectVisit.current(more).count,"new project has all recognised files listed")

        try put("history changed only",history)
        let historyChanged=ProjectScanner.scan(root).first{$0.id==first.id}!
        try check(reloaded.changes(in:historyChanged)==2 && reloaded.changeList(in:historyChanged)==changes,"historical archive updates do not inflate badge")
        try put("Historical evidence.",history)
        try fm.removeItem(at:alpha.appendingPathComponent("Previews/Recent/extra.png"))
        let removed=ProjectScanner.scan(root).first{$0.id==first.id}!
        try check(reloaded.changeList(in:removed).count==1,"missing files no longer appear as pending changes")
        reloaded.view(revisedProject)
        try check(reloaded.changes(in:revisedProject)==0 && reloaded.changeList(in:revisedProject).isEmpty,"mark all seen clears current changes")
        try check(reloaded.state(revised) == .changed,"acknowledging changes does not mark a build tested")
        try put("Updated status document.",status)
        let changedDocument=ProjectScanner.scan(root).first{$0.id==first.id}!
        try check(reloaded.changeList(in:changedDocument).count==1 && reloaded.changeList(in:changedDocument).first?.entry.file.name=="STATUS.md" && reloaded.changeList(in:changedDocument).first?.kind == .updated,"new modification after acknowledgement reappears")
        reloaded.view(changedDocument)
        reloaded.save(defaults)
        try check(DashboardPreferences.load(defaults).changeList(in:changedDocument).isEmpty,"acknowledgement survives relaunch")
        try check(reloaded.changes(in:LocalProject(root:root.appendingPathComponent("future"),documents:[],builds:[],media:[],summary:"",git:nil))==nil,"new project not confused with viewed project")

        reloaded.mark(revised);try check(reloaded.state(revised) == .tested,"mark revised build")
        try check(reloaded.reviewQueue(RecentFile.entries([revisedProject])).isEmpty,"marking revised build clears review queue")
        reloaded.toggle(first.id);reloaded.reviews.removeValue(forKey:revised.id);reloaded.save(defaults)
        let cleared=DashboardPreferences.load(defaults)
        try check(!cleared.favouriteIDs.contains(first.id) && cleared.state(revised) == .notMarked,"unpin and clear persist")
        let gallery=MediaGallery(media:first.media)
        try check(gallery.items.count==3,"include video clips in gallery")
        let a=gallery.items[0],b=gallery.items[1],c=gallery.items[2]
        try check(gallery.index(of:a)==0 && gallery.index(of:b)==1,"gallery position")
        try check(gallery.neighbour(of:a,step:1)==b && gallery.neighbour(of:b,step:-1)==a,"forward/backward")
        try check(gallery.neighbour(of:a,step:-1)==c && gallery.neighbour(of:c,step:1)==a,"wrap in both directions")
        try check(MediaGallery(media:[a]).neighbour(of:a,step:1)==a,"single screenshot")
        try check(MediaGallery(media:[]).neighbour(of:a,step:1)==nil,"empty gallery")
        let clip=first.media.first{$0.name.hasSuffix(".mp4")}!
        try check(ProjectScanner.playerEligible(clip),"native MP4 playback classification")
        try check(MediaSession(media:first.media,selected:clip)?.current==clip,"open clip directly")
        let unknown=LocalFile(url:first.root.appendingPathComponent("notes.txt"),modified:.distantPast,bytes:1)
        try check(gallery.neighbour(of:unknown,step:1)==nil,"missing selection")
        let pdf=LocalFile(url:first.root.appendingPathComponent("preview.pdf"),modified:.distantPast,bytes:1)
        try check(MediaSession(media:[clip,pdf],selected:pdf)?.current==pdf && !ProjectScanner.playerEligible(pdf),"Quick Look fallback classification")
        let sample=(0..<7).map { i in
            LocalFile(url:first.root.appendingPathComponent("image-\(i).png"),modified:.distantPast,bytes:1)
        }
        var session=MediaSession(media:sample+[sample[3]],selected:sample[3])!
        try check(session.items.count==7 && session.current==sample[3],"freeze image order; deduplicate paths")
        session.advance(1);try check(session.current==sample[4],"single step forward")
        session.advance(-1);try check(session.current==sample[3],"exact reverse")
        // Live scanner may reorder/remove/add files; open session is independent of it.
        let refreshed=Array(sample.reversed())+[sample[0]]
        try check(refreshed.first != session.items.first && session.items==sample,"refresh cannot change sequence")
        for i in 0..<21 {
            let before=session.current
            session.advance(1);session.advance(-1)
            try check(session.current==before,"right then left returns to same file, cycle \(i)")
            session.advance(1)
        }
        try check(session.current==sample[3],"three full rotations")
        for _ in 0..<7 {session.advance(-1)}
        try check(session.current==sample[3],"full reverse rotation")
        var singleton=MediaSession(media:[sample[0]],selected:sample[0])!
        singleton.advance(1);try check(singleton.index==0,"single item session")
        try check(MediaSession(media:[],selected:sample[0])==nil,"empty session")
        try check(ProjectScanner.read(first.documents.first{$0.name=="HISTORY.md"}!,under:first.root)=="Historical evidence.","history on demand")
        try check(initial.first{$0.root.lastPathComponent==empty.lastPathComponent}?.summary=="No readable STATUS.md yet.","missing status")
        try put("# Current\n\n## Next\n\nSecond task.",status)
        try mkdir(root.appendingPathComponent("new-project"))
        let later=ProjectScanner.scan(root,previous:initial)
        try check(later.count==3 && later.first{$0.root.lastPathComponent==alpha.lastPathComponent}?.summary=="Second task.","refresh updated status and discovers project")
        try check(try Data(contentsOf:history)==Data("Historical evidence.".utf8),"history unchanged")
        // Search index: exact name, filename, word/phrase content, optional history,
        // case insensitivity, incremental update and no reread on a query.
        var index=MemorySearchIndex()
        let snapshot=index.refresh(later,includeHistory:false)
        try check(snapshot.matches("ALPHA FARM",includeHistory:false).first?.record.kind == .project,"project title ranks first")
        try check(snapshot.matches("Second TASK",includeHistory:false).first?.record.title=="STATUS.md","document word search")
        let findLines=["# WASD Controls","**WASD** and wasd", "Visit [manual](https://example.invalid/wasd)", "café cafe"]
        let find=DocumentFind.matches(findLines,query:"wasd")
        try check(find == [.init(line:0,occurrence:0),.init(line:1,occurrence:0),.init(line:1,occurrence:1)],"highlight visible Markdown search hits only")
        try check(DocumentFind.matches(findLines,query:"CAFE").count==2,"diacritic-insensitive document matching")
        try check(DocumentFind.matches(findLines,query:"wasd AS").count==3,"overlapping terms merge")
        try check(DocumentFind.matches(findLines,query:"").isEmpty,"empty query has no highlights")
        let rendered=DocumentFind.rendered(findLines[1])
        let plain=String(rendered.characters)
        let ranges=DocumentFind.ranges(plain,query:"wasd")
        try check(ranges.count==2 && ranges.allSatisfy{Range<AttributedString.Index>($0,in:rendered) != nil},"match ranges convert into rendered styled text")

        try check(snapshot.matches("play.mp4",includeHistory:false).first?.record.kind == .media,"preview filename search")
        try check(snapshot.matches("historical evidence",includeHistory:false).isEmpty,"history excluded unless requested")
        let count=index.readCount
        _=index.refresh(later,includeHistory:false)
        try check(index.readCount==count,"unchanged documents not reread")
        let withHistory=index.refresh(later,includeHistory:true)
        try check(index.readCount==count+1,"only history added on demand")
        try check(withHistory.matches("historical evidence",includeHistory:true).first?.record.kind == .history,"history searched on demand")
        try check(withHistory.matches("historical evidence",includeHistory:false).isEmpty,"history filter")
        try put("# Current\n\n## Next\n\nThird unique task.",status)
        try fm.setAttributes([.modificationDate:Date().addingTimeInterval(5)],ofItemAtPath:status.path)
        let latest=ProjectScanner.scan(root)
        let updated=index.refresh(latest,includeHistory:false)
        try check(updated.matches("third unique",includeHistory:false).first?.record.kind == .document,"changed status indexed")
        try check(updated.matches("second task",includeHistory:false).isEmpty,"old content no longer indexed")
        try check(index.readCount==count+2,"one changed file reread")
        try check(latest.first?.root.lastPathComponent==alpha.lastPathComponent,"most recently modified project first")
        let actual=latest.first!.root
        try check(RelevantProjectChange.matches(root:actual.deletingLastPathComponent(),path:actual.appendingPathComponent("STATUS.md").path),"status change observed")
        try check(RelevantProjectChange.matches(root:actual.deletingLastPathComponent(),path:actual.appendingPathComponent("Previews/new/shot.png").path),"preview change observed")
        try check(RelevantProjectChange.matches(root:actual.deletingLastPathComponent(),path:actual.appendingPathComponent("Builds/Main.app/Contents/MacOS/game").path),"build changes observed")
        try check(!RelevantProjectChange.matches(root:actual.deletingLastPathComponent(),path:actual.appendingPathComponent("Unity/Library/Temp/foo").path),"unrelated Unity files ignored")
        try check(!RelevantProjectChange.matches(root:actual.deletingLastPathComponent(),path:actual.appendingPathComponent("Previews/Rollback/old.png").path),"rollback changes ignored")
    }
}
