import SwiftUI
import AppKit
import ImageIO
import AVKit
import Quartz
import UniformTypeIdentifiers
typealias PassiveState<Value> = SwiftUI.State<Value>

private enum DashboardType {
    static let small = Font.system(size:12)
    static let caption = Font.system(size:13)
    static let body = Font.system(size:15)
    static let subheading = Font.system(size:15,weight:.semibold)
    static let heading = Font.system(size:17,weight:.semibold)
    static let section = Font.system(size:22,weight:.bold)
    static let title = Font.system(size:32,weight:.bold)
}
struct PassivePalette {
    let dark: Bool
    func color(_ hex: UInt32) -> Color { Color(red:Double((hex>>16)&255)/255,green:Double((hex>>8)&255)/255,blue:Double(hex&255)/255) }
    var paper: Color {color(dark ? 0x211e19:0xf6edda)}
    var card: Color {color(dark ? 0x322d26:0xfffbf2)}
    var text: Color {color(dark ? 0xf9edd6:0x423222)}
    var muted: Color {color(dark ? 0xd1c2ac:0x675a49)}
    var green: Color {color(dark ? 0x9bd3ab:0x265b42)}
    var line: Color {text.opacity(0.14)}
}
extension View {
    func passiveCard(_ p:PassivePalette) -> some View {
        self.padding(14).background(p.card,in:RoundedRectangle(cornerRadius:14))
            .overlay(RoundedRectangle(cornerRadius:14).strokeBorder(p.line))
    }
}
@MainActor final class PassiveStore: ObservableObject {
    let root: URL
    @Published var projects=[LocalProject]()
    @Published private(set) var recent=[RecentFile]()
    @Published private(set) var preferences=DashboardPreferences.load()
    var theme:DashboardTheme {preferences.theme ?? .auto}
    @Published private(set) var systemDark=UserDefaults.standard.string(forKey:"AppleInterfaceStyle") == "Dark"
    var resolvedScheme:ColorScheme {theme.resolvedDark(systemDark:systemDark) ? .dark:.light}
    private var appearanceObservation:NSKeyValueObservation?
    private var appearanceNotification:NSObjectProtocol?
    private func syncSystemAppearance() {
        guard theme == .auto else{return}
        let dark=NSApplication.shared.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua
        if systemDark != dark {systemDark=dark}
    }
    private func applyAppearance() {
        // App-local override only. Clearing the AppKit override genuinely follows macOS.
        // Explicitly inject the resolved scheme into SwiftUI rather than relying on a
        // previously applied preferredColorScheme(nil) to reset an inherited value.
        let app=NSApplication.shared
        switch theme {
        case .auto:app.appearance=nil;syncSystemAppearance()
        case .dark:app.appearance=NSAppearance(named:.darkAqua)
        case .light:app.appearance=NSAppearance(named:.aqua)
        }
    }
    func setTheme(_ theme:DashboardTheme) {
        preferences.theme=theme;preferences.save();applyAppearance()
    }
    private func startAppearanceObservation() {
        guard appearanceObservation==nil else{return}
        applyAppearance()
        appearanceObservation=NSApplication.shared.observe(\.effectiveAppearance,options:[.new]){[weak self] _,_ in
            Task{@MainActor in self?.syncSystemAppearance()}
        }
        appearanceNotification=DistributedNotificationCenter.default().addObserver(forName:Notification.Name("AppleInterfaceThemeChangedNotification"),object:nil,queue:.main){[weak self] _ in
            Task{@MainActor in self?.syncSystemAppearance()}
        }
    }
    private func stopAppearanceObservation() {
        appearanceObservation?.invalidate();appearanceObservation=nil
        if let appearanceNotification {DistributedNotificationCenter.default().removeObserver(appearanceNotification)}
        appearanceNotification=nil
    }
    func isFavourite(_ id:String)->Bool {preferences.favouriteIDs.contains(id)}
    func toggleFavourite(_ id:String){preferences.toggle(id);preferences.save()}
    func markTested(_ file:LocalFile){preferences.mark(file);preferences.save()}
    func clearTested(_ file:LocalFile){preferences.reviews.removeValue(forKey:file.id);preferences.save()}
    func reviewState(_ file:LocalFile)->BuildReviewState {preferences.state(file)}
    func markChangesSeen(_ project:LocalProject) {preferences.view(project);preferences.save()}
    func unread(_ project:LocalProject)->Int? {preferences.changes(in:project)}
    func changeList(_ project:LocalProject)->[ProjectFileChange] {preferences.changeList(in:project)}
    var reviewQueue:[RecentFile] {preferences.reviewQueue(recent)}

    @Published var lastRefresh: Date?
    @Published var refreshing=false
    private var timer: Timer?
    private var watcher:ProjectChangeWatcher?
    private var externalWatchers=[String:ProjectChangeWatcher]()
    private var discoveryTimer:Timer?
    private var discoveryInFlight=false
    private var currentLocations=[ProjectLocation]()
    private var currentCollectionRoots=[URL]()
    private var lastRegistry=[ProjectLocation]()
    @Published private(set) var codexDiscoveryStatus="Checking local registry…"
    private var queuedEvent:Task<Void,Never>?
    private var refreshPending=false
    private var lastGitRefresh=Date.distantPast
    private func changedOnDisk() {
        guard queuedEvent==nil else{return}
        queuedEvent=Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(350))
            guard !Task.isCancelled,let self else{return}
            self.queuedEvent=nil
            self.refresh(git:Date().timeIntervalSince(self.lastGitRefresh)>=10)
        }
    }
    @Published var indexVersion=0
    @Published var indexing=false
    @Published var includeHistory=false
    private let indexService=SearchIndexService()
    private var indexGeneration=0
    private var searchPrepared=false
    private var indexTask:Task<Void,Never>?
    private var pressured=false
    private var memoryPressure:DispatchSourceMemoryPressure?
    private func startMemoryPressure() {
        guard memoryPressure==nil else{return}
        let source=DispatchSource.makeMemoryPressureSource(eventMask:[.normal,.warning,.critical],queue:.main)
        source.setEventHandler{[weak self,weak source] in
            guard let event=source?.data else{return}
            Task{@MainActor in
                guard let self else{return}
                if event.contains(.warning) || event.contains(.critical) {
                    await ThumbnailLoader.grid.purge()
                    await ThumbnailLoader.gallery.purge()
                    if !self.pressured {self.pressured=true;self.rebuildIndex()}
                } else if event.contains(.normal) {self.pressured=false}
            }
        }
        memoryPressure=source;source.resume()
    }
    func searchMatches(_ query:String,history:Bool)async->[SearchHit] {
        if !searchPrepared {searchPrepared=true;rebuildIndex()}
        if indexing {await indexTask?.value}
        guard !Task.isCancelled else{return []}
        return await indexService.matches(query,includeHistory:history)
    }
    func rebuildIndex() {
        guard searchPrepared else{return}
        indexGeneration+=1
        let generation=indexGeneration, projects=projects, history=includeHistory, pressure=pressured
        indexing=true
        indexTask?.cancel()
        indexTask=Task {
            let updated=await indexService.refresh(projects,includeHistory:history,pressure:pressure)
            guard !Task.isCancelled,indexGeneration==generation else{return}
            if let updated {indexVersion=updated}
            indexing=false
        }
    }
    func setHistory(_ on:Bool){guard includeHistory != on else{return};includeHistory=on;rebuildIndex()}
    init(root:URL=ProjectScanner.defaultRoot) { self.root=root }
    var autoDiscoverCodex:Bool {preferences.discoverCodex ?? true}
    var customFolders:[String] {preferences.customProjectPaths ?? []}
    var collectionFolders:[String] {preferences.projectCollectionPaths ?? []}
    func setAutoDiscoverCodex(_ on:Bool) {
        preferences.discoverCodex=on;preferences.save();refresh(git:true)
    }
    func addProjectFolder(collection:Bool=false) {
        let panel=NSOpenPanel()
        panel.title=collection ? "Add project collection" : "Add project folder"
        panel.message=collection ? "Choose folders whose immediate subfolders are projects. Newly added subfolders will appear automatically." : "Choose an individual project directory."
        panel.prompt=collection ? "Add Collection":"Add Folder"
        panel.canChooseDirectories=true;panel.canChooseFiles=false
        panel.allowsMultipleSelection=true;panel.canCreateDirectories=false
        panel.begin{[weak self] result in
            guard result == .OK,let self else{return}
            var paths=collection ? self.collectionFolders:self.customFolders
            let base=self.root.standardizedFileURL.resolvingSymlinksInPath().path
            for url in panel.urls {
                guard let root=ProjectDiscovery.valid(url),!paths.contains(root.path),
                      !collection || root.path != base else{continue}
                paths.append(root.path)
            }
            if collection {self.preferences.projectCollectionPaths=paths}
            else {self.preferences.customProjectPaths=paths}
            self.preferences.save();self.refresh(git:true)
        }
    }
    func removeProjectFolder(_ path:String,collection:Bool=false) {
        if collection {preferences.projectCollectionPaths=collectionFolders.filter{$0 != path}}
        else {preferences.customProjectPaths=customFolders.filter{$0 != path}}
        preferences.save();refresh(git:true)
    }
    private func synchronizeWatchers(_ locations:[ProjectLocation],collections:[URL]) {
        guard timer != nil else{return}
        let base=root.standardizedFileURL.resolvingSymlinksInPath().path
        let collectionIDs=Set(collections.map(\.path))
        let external=locations.filter{$0.root.deletingLastPathComponent().path != base && !collectionIDs.contains($0.root.deletingLastPathComponent().path)}
        var wanted=[String:(URL,Bool)]()
        for collection in collections where collection.path != base {wanted["collection:"+collection.path]=(collection,false)}
        for item in external {wanted["project:"+item.root.path]=(item.root,true)}
        for id in Array(externalWatchers.keys) where wanted[id]==nil {externalWatchers.removeValue(forKey:id)?.stop()}
        for (id,entry) in wanted where externalWatchers[id]==nil {
            let watcher=ProjectChangeWatcher(root:entry.0,exactProject:entry.1){[weak self] in Task{@MainActor in self?.changedOnDisk()}}
            if watcher.start(){externalWatchers[id]=watcher}
        }
    }
    private func discovery() async -> (locations:[ProjectLocation],collections:[URL]) {
        let base=root,auto=autoDiscoverCodex,custom=customFolders,selectedCollections=collectionFolders,old=lastRegistry
        let result=await Task.detached(priority:.utility) {
            let registry:[ProjectLocation],status:String
            if !auto {registry=[];status="Codex discovery off"}
            else if let database=CodexProjectRegistry.stateFile(in:CodexProjectRegistry.defaultDirectory) {
                // A locked or migrating database must not briefly remove projects.
                if let available=CodexProjectRegistry.read(database) {registry=available;status="Codex registry connected"}
                else {registry=old;status="Codex registry unavailable · using cached paths"}
            } else {registry=[];status="No local Codex registry found"}
            let collections=ProjectDiscovery.collectionRoots(container:base,additional:selectedCollections)
            return (ProjectDiscovery.locations(collectionRoots:collections,registry:registry,custom:custom),registry,status,collections)
        }.value
        if auto==autoDiscoverCodex && custom==customFolders && selectedCollections==collectionFolders {
            lastRegistry=result.1
            if codexDiscoveryStatus != result.2 {codexDiscoveryStatus=result.2}
        }
        return (result.0,result.3)
    }
    private func pollDiscovery() {
        guard !refreshing,!discoveryInFlight else{return}
        discoveryInFlight=true
        Task {
            let found=await discovery()
            discoveryInFlight=false
            guard timer != nil else{return}
            if found.locations != currentLocations || found.collections != currentCollectionRoots {refresh(git:true)}
        }
    }
    func refresh(git:Bool=false) {
        syncSystemAppearance()
        guard !refreshing else {refreshPending=true;return}
        refreshing=true
        if git {lastGitRefresh=Date()}
        let previous=projects
        Task {
            let found=await discovery()
            let result=await Task.detached(priority:.utility){ProjectScanner.scanLocations(found.locations,previous:previous,checkGit:git)}.value
            currentLocations=found.locations;currentCollectionRoots=found.collections;synchronizeWatchers(found.locations,collections:found.collections)
            if !result.isEmpty && preferences.visits==nil {preferences.initializeVisits(result);preferences.save()}
            if projects != result { projects=result;recent=RecentFile.entries(result);rebuildIndex() }
            lastRefresh=Date(); refreshing=false
            if refreshPending {refreshPending=false;changedOnDisk()}
        }
    }
    func start() {
        guard timer==nil else {return}
        startAppearanceObservation();startMemoryPressure()
        let watcher=ProjectChangeWatcher(root:root){[weak self] in Task{@MainActor in self?.changedOnDisk()}}
        let watching=watcher.start()
        self.watcher=watcher
        timer=Timer.scheduledTimer(withTimeInterval:watching ? 60:12,repeats:true){[weak self] _ in
            Task{@MainActor in self?.refresh(git:true)}
        }
        // Cheap registry/directory membership check only; full scans happen on change.
        discoveryTimer=Timer.scheduledTimer(withTimeInterval:8,repeats:true){[weak self] _ in
            Task{@MainActor in self?.pollDiscovery()}
        }
        refresh(git:true)
    }
    func stop() {
        memoryPressure?.cancel();memoryPressure=nil;pressured=false
        stopAppearanceObservation();timer?.invalidate();timer=nil;discoveryTimer?.invalidate();discoveryTimer=nil
        watcher?.stop();watcher=nil;externalWatchers.values.forEach{$0.stop()};externalWatchers.removeAll()
        queuedEvent?.cancel();queuedEvent=nil;refreshPending=false
    }

}

struct ProjectDocument: View {
    let file:LocalFile
    let project:LocalProject
    let palette:PassivePalette
    @PassiveState private var lines:[String]? = nil
    @PassiveState private var matches=[DocumentFind.Match]()
    @PassiveState private var currentMatch=0
    @PassiveState private var loading=true
    let done:()->Void
    var openProject:(()->Void)? = nil
    let maximised:Bool
    let toggleMaximise:()->Void
    @PassiveState private var findQuery:String
    @PassiveState private var appliedFindQuery=""
    @PassiveState private var finding=false
    @PassiveState private var documentRevision=0
    @PassiveState private var findRevision=0
    @FocusState private var findFocused:Bool
    @PassiveState private var showingChanges:Bool
    @PassiveState private var hasOpenedDocument:Bool
    @PassiveState private var automaticHistory:Bool
    let changeEntry:Bool
    @PassiveState private var selectedHunk:Int? = nil
    @PassiveState private var diffOutline:LocalGitChanges.Outline? = nil
    @PassiveState private var gitChanges:LocalGitChanges.Result? = nil
    @PassiveState private var changeRefresh=0
    @PassiveState private var gitBasis=LocalGitChanges.Basis.working
    private struct DocumentLoad:Equatable {let file:LocalFile;let needed:Bool}
    private struct FindInput:Equatable {let query:String;let revision:Int}
    private var findInput:FindInput {FindInput(query:findQuery,revision:documentRevision)}
    init(file:LocalFile,project:LocalProject,palette:PassivePalette,done:@escaping ()->Void,openProject:(()->Void)?=nil,query:String="",changeEntry:Bool=false,maximised:Bool=false,toggleMaximise:@escaping ()->Void={}){
        self.file=file;self.project=project;self.palette=palette;self.done=done;self.openProject=openProject
        self.changeEntry=changeEntry;self.maximised=maximised;self.toggleMaximise=toggleMaximise
        _showingChanges=PassiveState(wrappedValue:changeEntry)
        _hasOpenedDocument=PassiveState(wrappedValue:!changeEntry)
        _automaticHistory=PassiveState(wrappedValue:changeEntry)
        _findQuery=PassiveState(wrappedValue:query)
    }
    private var isFinding:Bool {!LocalSearch.words(appliedFindQuery).isEmpty}
    private func highlighted(_ line:String,at index:Int)->AttributedString {
        var value=DocumentFind.rendered(line)
        guard isFinding else{return value}
        let plain=String(value.characters)
        let ranges=DocumentFind.ranges(plain,query:appliedFindQuery)
        let active=matches.indices.contains(currentMatch) ? matches[currentMatch]:nil
        for (occurrence,range) in ranges.enumerated() {
            guard let converted=Range<AttributedString.Index>(range,in:value) else{continue}
            let selected=active?.line==index && active?.occurrence==occurrence
            value[converted].backgroundColor=palette.color(palette.dark ? (selected ? 0xffd04e:0xf2b94c) : (selected ? 0xeeb45c:0xd4c08a))
            value[converted].foregroundColor=palette.color(0x2f2113)
        }
        return value
    }
    private func stepMatch(_ delta:Int){
        guard !finding,!matches.isEmpty else{return}
        currentMatch=(currentMatch+delta+matches.count)%matches.count
    }
    private var findBar:some View {
        HStack(spacing:8){
            Button{findFocused=true}label:{Image(systemName:"magnifyingglass").foregroundStyle(palette.muted)}
                .buttonStyle(.borderless).keyboardShortcut("f",modifiers:.command).help("Find in document (⌘F)").accessibilityLabel("Focus document find")
            TextField("Find in document",text:$findQuery).textFieldStyle(.roundedBorder)
                .font(DashboardType.body).focused($findFocused).onSubmit{stepMatch(1)}
                .accessibilityLabel("Find in document")
            if !findQuery.isEmpty {
                Button{findQuery="";findFocused=true}label:{Image(systemName:"xmark.circle.fill")}
                    .buttonStyle(.borderless).help("Clear find").accessibilityLabel("Clear document find")
                Text(finding || appliedFindQuery != findQuery ? "Finding…" : matches.isEmpty ? "No matches" : "\(currentMatch+1) of \(matches.count)").font(DashboardType.caption).foregroundStyle(palette.muted).monospacedDigit().lineLimit(1)
            }
            Button{stepMatch(-1)}label:{Image(systemName:"chevron.up")}.help("Previous match").accessibilityLabel("Previous match").disabled(finding || matches.count<2)
            Button{stepMatch(1)}label:{Image(systemName:"chevron.down")}.help("Next match").accessibilityLabel("Next match").disabled(finding || matches.count<2)
        }.padding(8).background(palette.card,in:RoundedRectangle(cornerRadius:8))
    }
    private var documentHeading:some View {
        VStack(alignment:.leading,spacing:3){
            Text(file.prettyName).font(DashboardType.section).lineLimit(2)
            Text(project.name+" · "+file.modified.formatted(date:.abbreviated,time:.shortened)).font(DashboardType.caption).foregroundStyle(palette.muted).lineLimit(2)
        }
    }
    @ViewBuilder private var documentActionButtons:some View {
        if let openProject {Button("Open project",action:openProject)}
        Button("Reveal in Finder"){NSWorkspace.shared.activateFileViewerSelecting([file.url])}
    }
    private var changesPane:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:8) {
                VStack(alignment:.leading,spacing:2) {
                    Text(gitBasis == .working ? "Working file vs. HEAD" : "Latest commit vs. its first parent").font(DashboardType.subheading)
                    Text(gitBasis == .working ? "Includes staged and unstaged edits." : "Latest commit affecting this path. Renamed paths appear as additions.")
                        .font(DashboardType.caption).foregroundStyle(palette.muted)
                    if case .committed(let id,_) = gitChanges { Text("Commit " + id).font(DashboardType.caption.monospacedDigit()).foregroundStyle(palette.muted) }
                }
                Spacer(minLength:4)
                Button("Refresh") {resetChanges();changeRefresh+=1}.help("Reread working file and HEAD").disabled(gitChanges==nil)
            }
            Button(gitBasis == .working ? "Show latest committed change" : "Show working-file changes") {
                gitBasis = gitBasis == .working ? .latestCommit : .working
                automaticHistory=false;resetChanges();changeRefresh+=1
            }
            if changeEntry {
                Text("Git comparison, not a snapshot from your last review.")
                    .font(DashboardType.caption).foregroundStyle(palette.muted)
            }
            Group {
              if let gitChanges {
                if let lines=gitChanges.lines,let diffOutline {
                    VStack(alignment:.leading,spacing:6) {
                    HStack(spacing:8) {
                        Text("+\(diffOutline.additions)").foregroundStyle(palette.green)
                            .accessibilityLabel("\(diffOutline.additions) added lines")
                        Text("−\(diffOutline.removals)").foregroundStyle(palette.color(palette.dark ? 0xffaaa2 : 0x982b2d))
                            .accessibilityLabel("\(diffOutline.removals) removed lines")
                        if diffOutline.truncated {Text("shown").foregroundStyle(palette.muted)}
                        Spacer(minLength:4)
                        Text(selectedHunk.map{"\($0+1) of \(diffOutline.hunks.count)"} ??
                             "\(diffOutline.hunks.count) " + (diffOutline.hunks.count == 1 ? "section" : "sections"))
                            .foregroundStyle(palette.muted).lineLimit(1)
                        Button{stepHunk(-1)}label:{Image(systemName:"chevron.up")}
                            .accessibilityLabel("Previous change section").help("Previous change section")
                            .disabled(diffOutline.hunks.isEmpty)
                        Button{stepHunk(1)}label:{Image(systemName:"chevron.down")}
                            .accessibilityLabel("Next change section").help("Next change section")
                            .disabled(diffOutline.hunks.isEmpty)
                    }.font(DashboardType.caption.monospacedDigit())
                    ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:0) {
                            ForEach(lines.indices,id:\.self) { i in
                                let line=lines[i]
                                let marker = line.first
                                let isDiffRow = marker == "+" || marker == "-" || marker == " "
                                let tint = marker == "+" ? palette.green : marker == "-" ? palette.color(palette.dark ? 0xffaaa2 : 0x982b2d) : palette.text
                                Group {
                                    if isDiffRow {
                                        HStack(alignment:.top,spacing:8) {
                                            Text(verbatim:String(marker ?? " "))
                                                .frame(width:12,alignment:.center)
                                                .accessibilityHidden(true)
                                            let content = String(line.dropFirst())
                                            Text(verbatim:content.isEmpty ? " " : content)
                                                .frame(maxWidth:.infinity,alignment:.leading)
                                                .accessibilityLabel(Text(verbatim:line))
                                        }
                                    } else {
                                        Text(verbatim:line.isEmpty ? " " : line)
                                    }
                                }
                                .foregroundStyle(tint)
                                .padding(.horizontal,7).padding(.vertical,2)
                                .frame(minWidth:140,maxWidth:.infinity,alignment:.leading)
                                .background { Rectangle().fill(marker == "+" ? palette.green.opacity(0.10) : marker == "-" ? Color.red.opacity(0.09) : line.hasPrefix("@@") ? palette.text.opacity(0.07) : .clear) }
                                .id(i)
                            }
                        }.font(.system(.callout,design:.monospaced)).textSelection(.enabled)
                            .frame(maxWidth:.infinity,alignment:.leading)
                    }.background { Rectangle().fill(palette.card) }
                    .clipShape(RoundedRectangle(cornerRadius:8,style:.continuous))
                    .onChange(of:selectedHunk) { _,i in
                        if let i,diffOutline.hunks.indices.contains(i) {proxy.scrollTo(diffOutline.hunks[i],anchor:.top)}
                    }
                    }
                    }
                } else {
                    ContentUnavailableView("No changes to display",systemImage:"doc.text.magnifyingglass",description:Text(gitChanges.explanation))
                }
              } else {ProgressView("Reading Git changes…")}
            }
            // All states occupy the same remainder of the preview. The next mode
            // or an empty diff must not collapse the stack to its intrinsic size.
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.center)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .task(id:changeRefresh) {
            let file=file,root=project.root,basis=gitBasis
            let checkHistory=automaticHistory
            automaticHistory=false
            let work=Task.detached(priority:.utility){LocalGitChanges.load(file,under:root,basis:basis)}
            var result=await work.value
            guard !Task.isCancelled else{return}
            if checkHistory && basis == .working && result == .clean {
                gitBasis = .latestCommit
                result=await Task.detached(priority:.utility){LocalGitChanges.load(file,under:root,basis:.latestCommit)}.value
                guard !Task.isCancelled else{return}
            }
            diffOutline=result.lines.map(LocalGitChanges.Outline.init)
            gitChanges=result
        }
    }
    private func resetChanges(){gitChanges=nil;diffOutline=nil;selectedHunk=nil}
    private func stepHunk(_ direction:Int) {
        guard let count=diffOutline?.hunks.count,count>0 else{return}
        if let previous=selectedHunk {selectedHunk=(previous+direction+count)%count}
        else {selectedHunk=direction>0 ? 0 : count-1}
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            CentredPreviewHeader(maximised:maximised,toggle:toggleMaximise,done:done){
                documentHeading
            } actions:{
                documentActionButtons
            }
            Divider()

            Button(showingChanges ? "Show document" : "Show changes") {
                showingChanges.toggle()
                if !showingChanges { hasOpenedDocument=true;automaticHistory=false;resetChanges();gitBasis = .working }
            }.help("Compare this tracked text file with Git HEAD")
            if showingChanges {changesPane}
            else if loading {ProgressView("Reading local file…").frame(maxWidth:.infinity,maxHeight:.infinity)}
            else if let lines {
                findBar
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:4) {
                            ForEach(Array(lines.enumerated()),id:\.offset){ index,line in
                                Group {
                                    if line.hasPrefix("#") {
                                        Text(highlighted(line,at:index)).font(line.hasPrefix("###") ? DashboardType.heading:Font.system(size:20,weight:.bold)).padding(.top,8)
                                    } else if line.isEmpty { Spacer().frame(height:4) }
                                    else {
                                        Text(highlighted(line,at:index)).font(DashboardType.body).frame(maxWidth:.infinity,alignment:.leading)
                                    }
                                }.id(index)
                            }
                        }.textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(5)
                    }
                    .task(id:findRevision) {
                        guard let first=matches.first else{return}
                        await Task.yield()
                        proxy.scrollTo(first.line,anchor:.center)
                    }
                    .onChange(of:currentMatch){_,index in
                        if matches.indices.contains(index) {proxy.scrollTo(matches[index].line,anchor:.center)}
                    }
                }
            } else {ContentUnavailableView("Document unavailable",systemImage:"doc",description:Text("The file is missing, unreadable, or exceeds 2 MB."))}
        }.font(DashboardType.body).foregroundStyle(palette.text).padding(20)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .background(palette.paper)
        .task(id:DocumentLoad(file:file,needed:hasOpenedDocument)) {
            guard hasOpenedDocument else{return}
            loading=true
            let file=file,root=project.root
            let result=await Task.detached(priority:.utility){
                ProjectScanner.read(file,under:root)?.components(separatedBy:.newlines)
            }.value
            guard !Task.isCancelled else{return}
            lines=result;documentRevision+=1;loading=false
        }
        .task(id:findInput) {
            let request=findInput
            guard let lines else{return}
            appliedFindQuery="";matches=[];currentMatch=0
            if LocalSearch.words(request.query).isEmpty {appliedFindQuery=request.query;finding=false;return}
            finding=true
            // Debounce typing, reuse the already-read local document and cancel superseded scans.
            do {try await Task.sleep(for:.milliseconds(100))}catch{return}
            let work=Task.detached(priority:.userInitiated){DocumentFind.matches(lines,query:request.query)}
            let result=await withTaskCancellationHandler{await work.value}onCancel:{work.cancel()}
            guard !Task.isCancelled,findInput==request else{return}
            matches=result;currentMatch=0;appliedFindQuery=request.query;finding=false;findRevision+=1
        }
        .onDisappear{lines=nil;matches=[];appliedFindQuery="";loading=true;resetChanges();showingChanges=false}
        .environment(\.openURL,OpenURLAction{ url in
            // Local links are explicit user clicks; only reveal files inside the project.
            if let scheme=url.scheme, scheme == "https" || scheme == "http" { return .systemAction }
            let destination=url.isFileURL ? url : project.root.appendingPathComponent(url.path.removingPercentEncoding ?? url.path)
            if ProjectScanner.safe(destination.standardizedFileURL,under:project.root),FileManager.default.fileExists(atPath:destination.path){
                NSWorkspace.shared.activateFileViewerSelecting([destination]);return .handled
            }
            return .discarded
        })
    }
}
/// Bounded in-memory cache; decode files on utility actors, never on the UI thread.
/// The large preview queue is separate so opening a photo never waits behind the grid.
actor ThumbnailLoader {
    static let grid=ThumbnailLoader(budget:48*1024*1024)
    static let gallery=ThumbnailLoader(budget:64*1024*1024)
    private let cache=NSCache<NSString,CGImage>()
    init(budget:Int){cache.totalCostLimit=budget;cache.countLimit=120}
    func purge(){cache.removeAllObjects()}
    func image(_ file:LocalFile,root:URL,size:Int)->CGImage? {
        guard !Task.isCancelled, ProjectScanner.imageExts.contains(file.url.pathExtension.lowercased()),ProjectScanner.safe(file.url,under:root) else{return nil}
        let key="\(file.id)|\(file.modified.timeIntervalSinceReferenceDate)|\(file.bytes)|\(size)" as NSString
        if let cached=cache.object(forKey:key){return cached}
        guard let source=CGImageSourceCreateWithURL(file.url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
              let cg=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:size,kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceShouldCacheImmediately:true] as CFDictionary) else{return nil}
        if !Task.isCancelled {cache.setObject(cg,forKey:key,cost:cg.bytesPerRow*cg.height);return cg}
        return nil
    }
}

struct PassiveThumbnail: View {
    let file:LocalFile
    let root:URL
    let size:Int
    @PassiveState private var image:NSImage?
    var body:some View {
        Group {
            if let image { Image(nsImage:image).resizable().scaledToFit() }
            else { Image(systemName:ProjectScanner.videoExts.contains(file.url.pathExtension.lowercased()) ? "play.rectangle.fill" : ProjectScanner.audioExts.contains(file.url.pathExtension.lowercased()) ? "waveform" : ProjectScanner.quickLookExts.contains(file.url.pathExtension.lowercased()) ? "doc.richtext":"photo").font(.title).foregroundStyle(.secondary) }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .task(id:file) {
            image=nil
            let loader=size>500 ? ThumbnailLoader.gallery : ThumbnailLoader.grid
            guard let cg=await loader.image(file,root:root,size:size),!Task.isCancelled else{return}
            image=NSImage(cgImage:cg,size:.zero)
        }.onDisappear{image=nil}
    }
}
struct NativePlayer: NSViewRepresentable {
    let player:AVPlayer
    func makeNSView(context:Context) -> AVPlayerView {
        let view=AVPlayerView()
        view.controlsStyle = .inline
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }
    func updateNSView(_ view:AVPlayerView,context:Context){if view.player !== player {view.player=player}}
    static func dismantleNSView(_ view:AVPlayerView,coordinator:()) {view.player?.pause();view.player=nil}
}
struct NativeQuickLook: NSViewRepresentable {
    let url:URL
    func makeNSView(context:Context) -> QLPreviewView {
        let view=QLPreviewView(frame:.zero,style:.normal)!
        view.autostarts=false
        view.previewItem=url as NSURL
        return view
    }
    func updateNSView(_ view:QLPreviewView,context:Context) {
        if (view.previewItem as? NSURL) != (url as NSURL) {view.previewItem=url as NSURL}
    }
    static func dismantleNSView(_ view:QLPreviewView,coordinator:()) {view.close()}
}
struct MediaPreview: View {
    let file:LocalFile
    let root:URL
    let close:()->Void
    @PassiveState private var player:AVPlayer?
    @PassiveState private var unavailable=false
    @PassiveState private var checking=true
    @PassiveState private var observation:NSKeyValueObservation?
    var ext:String {file.url.pathExtension.lowercased()}
    var body:some View {
        Group {
            if !ProjectScanner.safe(file.url,under:root) || !FileManager.default.fileExists(atPath:file.url.path) {
                ContentUnavailableView("File unavailable",systemImage:"doc.questionmark",description:Text("This file is no longer in the project."))
            } else if ProjectScanner.imageExts.contains(ext) {
                Button(action:close){PassiveThumbnail(file:file,root:root,size:2400).frame(maxWidth:.infinity,maxHeight:.infinity)}.buttonStyle(.plain).accessibilityLabel("Close image")
            } else if ProjectScanner.playerEligible(file) && !unavailable {
                if let player {NativePlayer(player:player)}
                else if checking {ProgressView("Loading local media…")}
            } else {
                VStack(spacing:6) {
                    NativeQuickLook(url:file.url)
                    Text("Quick Look preview · use Open for the default app if this format is unsupported.").font(DashboardType.caption).foregroundStyle(.secondary)
                }
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .task(id:file.id) {
            guard ProjectScanner.playerEligible(file), ProjectScanner.safe(file.url,under:root) else{return}
            let asset=AVURLAsset(url:file.url)
            do {
                let playable=try await asset.load(.isPlayable)
                guard !Task.isCancelled else{return}
                if playable {
                    let item=AVPlayerItem(asset:asset)
                    let candidate=AVPlayer(playerItem:item)
                    candidate.pause()
                    player=candidate
                    observation=item.observe(\.status,options:[.new,.initial]) {item,_ in
                        if item.status == .failed {
                            Task{@MainActor in
                                candidate.pause()
                                unavailable=true
                            }
                        }
                    }
                } else {unavailable=true}
            } catch {if !Task.isCancelled {unavailable=true}}
            checking=false
        }
        .onDisappear{observation?.invalidate();observation=nil;player?.pause();player?.replaceCurrentItem(with:nil);player=nil}
    }
}

/// Handle the gallery's keys only in its own window, before SwiftUI focus traversal.
struct GalleryKeys: NSViewRepresentable {
    let onStep:(Int)->Void
    let onClose:()->Void
    func makeNSView(context:Context) -> KeyView {
        let view=KeyView()
        view.onStep=onStep
        view.onClose=onClose
        return view
    }
    func updateNSView(_ nsView:KeyView,context:Context) {
        nsView.onStep=onStep
        nsView.onClose=onClose
    }
    static func dismantleNSView(_ nsView:KeyView,coordinator:()) {nsView.stop()}
    final class KeyView:NSView {
        var onStep:(Int)->Void={_ in}
        var onClose:()->Void={}
        private var monitor:Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else{return}
            monitor=NSEvent.addLocalMonitorForEvents(matching:.keyDown){[weak self] event in
                guard let self,let window=self.window,event.window === window,
                      event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty else{return event}
                switch event.keyCode {
                case 123: if !event.isARepeat {self.onStep(-1)};return nil
                case 124: if !event.isARepeat {self.onStep(1)};return nil
                case 53: if !event.isARepeat {self.onClose()};return nil
                default: return event
                }
            }
        }
        func stop(){if let monitor {NSEvent.removeMonitor(monitor);self.monitor=nil}}
        deinit {if let monitor {NSEvent.removeMonitor(monitor)}}
    }
}

/// Shared native-style preview controls. Expansion stays inside the current window.
private struct PreviewMaximiseButton:View {
    let maximised:Bool
    let action:()->Void
    var body:some View {
        Button(action:action){
            Label(maximised ? "Restore" : "Maximise",systemImage:maximised ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .labelStyle(.titleAndIcon)
        }
        .accessibilityLabel(maximised ? "Restore preview" : "Maximise preview")
        .help(maximised ? "Return to the default preview size" : "Fill the Dashboard window")
    }
}

/// Three equalised columns keep the main preview control exactly centred.
private struct PreviewHeaderLayout:Layout {
    let spacing:CGFloat = 8
    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ())->CGSize {
        guard subviews.count==3 else{return .zero}
        let middle=subviews[1].sizeThatFits(.unspecified)
        let idealSide=max(subviews[0].sizeThatFits(.unspecified).width,subviews[2].sizeThatFits(.unspecified).width)
        let width=proposal.width ?? (idealSide*2+middle.width+spacing*2)
        let side=max(0,(width-middle.width-spacing*2)/2)
        let sideProposal=ProposedViewSize(width:side,height:nil)
        let height=max(middle.height,subviews[0].sizeThatFits(sideProposal).height,subviews[2].sizeThatFits(sideProposal).height)
        return CGSize(width:width,height:height)
    }
    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()){
        guard subviews.count==3 else{return}
        let middle=subviews[1].sizeThatFits(.unspecified)
        let side=max(0,(bounds.width-middle.width-spacing*2)/2)
        let sideProposal=ProposedViewSize(width:side,height:nil)
        subviews[0].place(at:CGPoint(x:bounds.minX,y:bounds.midY),anchor:.leading,proposal:sideProposal)
        subviews[1].place(at:CGPoint(x:bounds.midX,y:bounds.midY),anchor:.center,proposal:.unspecified)
        subviews[2].place(at:CGPoint(x:bounds.maxX,y:bounds.midY),anchor:.trailing,proposal:sideProposal)
    }
}
private struct CentredPreviewHeader<Heading:View,Actions:View>:View {
    let heading:Heading
    let actions:Actions
    let maximised:Bool
    let toggle:()->Void
    let done:()->Void
    init(maximised:Bool,toggle:@escaping ()->Void,done:@escaping ()->Void,@ViewBuilder heading:()->Heading,@ViewBuilder actions:()->Actions){
        self.heading=heading();self.actions=actions();self.maximised=maximised;self.toggle=toggle;self.done=done
    }
    private var maximise:some View {PreviewMaximiseButton(maximised:maximised,action:toggle)}
    private var close:some View {Button("Done",action:done).keyboardShortcut(.cancelAction)}
    var body:some View {
        ViewThatFits(in:.horizontal){
            PreviewHeaderLayout{
                heading
                maximise
                HStack(spacing:8){actions;close}
            }
            VStack(alignment:.leading,spacing:6){
                heading
                PreviewHeaderLayout{
                    Color.clear.frame(width:0,height:0)
                    maximise
                    close
                }
                HStack(spacing:6){Spacer(minLength:0);actions}.controlSize(.small)
            }
        }
    }
}

private struct MaximisablePreview<Content:View>:View {
    let container:CGSize
    let initial:CGSize
    let minimum:CGSize
    let palette:PassivePalette
    let maximised:Bool
    let content:Content
    init(container:CGSize,initial:CGSize,minimum:CGSize,palette:PassivePalette,maximised:Bool,@ViewBuilder content:()->Content) {
        self.container=container;self.initial=initial;self.minimum=minimum;self.palette=palette;self.maximised=maximised;self.content=content()
    }
    private var size:CGSize {PreviewSizing.size(initial,minimum:minimum,in:container,maximised:maximised)}
    var body:some View {
        content.frame(width:size.width,height:size.height)
            .background(palette.paper)
            .clipShape(RoundedRectangle(cornerRadius:maximised ? 0 : 16))
            .shadow(radius:maximised ? 0 : 20)
    }
}

/// Only the visible scroll view is mounted. Restore its last measured logical
/// offset after the lazy content has laid out; updates never touch the filesystem.
private struct RememberedProjectScroll<Content:View>:View {
    let initialOffset:CGFloat
    let save:(CGFloat)->Void
    @ViewBuilder let content:()->Content
    @PassiveState private var scroll=ScrollPosition()
    @PassiveState private var restoring=true
    @PassiveState private var current:CGFloat=0
    var body:some View {
        ScrollView {content()}
            .scrollPosition($scroll)
            .onScrollGeometryChange(for:CGFloat.self) { g in
                max(0,g.contentOffset.y+g.contentInsets.top)
            } action: { _,new in
                current=new
                if !restoring {save(new)}
            }
            .onScrollPhaseChange { _,phase in
                // If someone scrolls immediately, their input takes priority.
                if phase == .interacting || phase == .tracking {restoring=false}
                if phase == .idle && !restoring {save(current)}
            }
            .task {
                if initialOffset>0 {
                    await Task.yield()
                    guard !Task.isCancelled,restoring else{return}
                    scroll.scrollTo(y:initialOffset)
                    try? await Task.sleep(for:.milliseconds(100))
                }
                guard !Task.isCancelled else{return}
                restoring=false
            }
    }
}

struct PassiveHome: View {
    @ObservedObject var store:PassiveStore
    @Environment(\.colorScheme) private var scheme
    let autoRefresh:Bool
    @PassiveState private var projectTabs:ProjectTabState
    private var selected:String? {projectTabs.selected}
    init(store:PassiveStore, initialProject:String?=nil, autoRefresh:Bool=true) { self.store=store; self.autoRefresh=autoRefresh; self._projectTabs=PassiveState(wrappedValue:ProjectTabState(initial:initialProject)) }
    private enum HomeTab:String,CaseIterable {case projects="Projects",recent="Recent activity",favourites="Favourites",review="Review"}
    @PassiveState private var tab:HomeTab = .projects
    @PassiveState private var recentFilter="All"
    private enum FileDisplayMode:String,CaseIterable {case list="List",gallery="Gallery"}
    @PassiveState private var recentMode:FileDisplayMode = .list
    @PassiveState private var projectMediaModes:[String:FileDisplayMode] = [:]
    @PassiveState private var reviewProjectID:String?
    private var changesExpanded:Bool {
        get {selected.map{projectTabs.expanded.contains($0)} ?? false}
        nonmutating set {if let selected {projectTabs.setChanges(newValue,for:selected)}}
    }
    @PassiveState private var previewProjectID:String?
    @PassiveState private var previewQuery=""
    @PassiveState private var previewChangeEntry=false
    @PassiveState private var previewMaximised=false
    @PassiveState private var buildDetail:LocalFile?
    @PassiveState private var document:LocalFile?
    @PassiveState private var gallery:MediaSession?
    @PassiveState private var search=""
    @FocusState private var searchFocused:Bool
    @PassiveState private var hits=[SearchHit]()
    @PassiveState private var lastQuery=""
    private struct SearchInput:Equatable {let query:String;let history:Bool;let revision:Int}
    private var input:SearchInput {SearchInput(query:search,history:store.includeHistory,revision:store.indexVersion)}
    private var searching:Bool {!search.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
    var palette:PassivePalette {PassivePalette(dark:scheme == .dark)}
    var project:LocalProject? {store.projects.first{$0.id==selected}}
    private var previewProject:LocalProject? {
        store.projects.first{$0.id==(previewProjectID ?? selected)}
    }
    private func closePreview() {
        if gallery != nil {Task{await ThumbnailLoader.gallery.purge()}}
        document=nil;gallery=nil;buildDetail=nil;previewProjectID=nil;previewQuery="";previewChangeEntry=false;previewMaximised=false
    }
    private func goToProject(_ project:LocalProject,showChanges:Bool=false){
        closePreview()
        projectTabs.open(project.id,showChanges:showChanges)
    }
    private func togglePreviewMaximised(){previewMaximised.toggle()}
    private var openPreviewProject:(()->Void)? {
        guard let p=previewProject,selected != p.id else{return nil}
        return {goToProject(p)}
    }
    var shown:[LocalProject] {
        store.projects.filter{store.isFavourite($0.id)} + store.projects.filter{!store.isFavourite($0.id)}
    }
    private var favouriteFiles:[RecentFile] {store.recent.filter{($0.kind == .document || $0.kind == .history) && store.isFavourite($0.file.id)}}
    private var visibleRecent:[RecentFile] {
        store.recent.filter{entry in
            switch recentFilter {
            case "Documents":return entry.kind == .document || entry.kind == .history
            case "Builds":return entry.kind == .build
            case "Media":return entry.kind == .media
            default:return true
            }
        }
    }
    var body:some View {
        GeometryReader { geometry in
            VStack(spacing:0) {
                header
                Divider()
                if let project {
                    RememberedProjectScroll(initialOffset:projectTabs.offsets[project.id] ?? 0,save:{projectTabs.setOffset($0,for:project.id)}) {
                        detail(project).padding(20).frame(maxWidth:1100).frame(maxWidth:.infinity)
                    }.id(project.id)
                } else {
                    ScrollView {
                        VStack(alignment:.leading,spacing:14) {
                            if searching {
                                searchResults
                            } else if tab == .recent {
                                recentView
                            } else if tab == .favourites {
                                favouritesView
                            } else if tab == .review {
                                reviewView
                            } else {
                                HStack {
                                    Text("Local projects").font(DashboardType.section)
                                    Spacer()
                                    projectSourcesMenu
                                }
                                Text("Read-only · directly from local project files").font(DashboardType.body).foregroundStyle(palette.green)
                                if shown.isEmpty {ContentUnavailableView("No projects",systemImage:"folder",description:Text("Open a local project in Codex or add a project folder or collection."))}
                                LazyVGrid(columns:[GridItem(.adaptive(minimum: min(300, max(190,geometry.size.width-44))),spacing:14)],spacing:14) {
                                    ForEach(shown){ project in projectCard(project) }
                                }
                            }
                        }.padding(20).frame(maxWidth:1100).frame(maxWidth:.infinity)
                    }
                }
                Divider()
                HStack(spacing:8){
                    Circle().fill(palette.green).frame(width:7,height:7)
                    Text("Local files only").font(DashboardType.caption.weight(.medium))
                    Spacer()
                    if let date=store.lastRefresh {Text("Refreshed "+date.formatted(date:.omitted,time:.shortened)).font(DashboardType.caption)}
                }.padding(.horizontal,16).padding(.vertical,9).foregroundStyle(palette.muted)
            }.foregroundStyle(palette.text).background(palette.paper)
            .disabled(document != nil || gallery != nil || buildDetail != nil)
        }.frame(minWidth:420,minHeight:420).font(DashboardType.body).defaultFocus($searchFocused,true)
        .task(id:input) {
            let request=input
            if !searching {hits=[];lastQuery="";return}
            try? await Task.sleep(for:.milliseconds(120))
            guard !Task.isCancelled else{return}
            let results=await store.searchMatches(request.query,history:request.history)
            if !Task.isCancelled && input==request {hits=results;lastQuery=request.query}
        }
        .onAppear{
            if autoRefresh {
                store.start()
                if selected==nil {searchFocused=true}
            }
        }.onDisappear{if autoRefresh{store.stop()}}
        .onChange(of:selected){old,new in
            if old != nil && old != new {
                Task{await ThumbnailLoader.grid.purge();await ThumbnailLoader.gallery.purge()}
            }
        }
        .onChange(of:store.projects){_,new in
            let available=Set(new.map(\.id))
            if let selected,!available.contains(selected) {closePreview()}
            projectTabs.reconcile(available)
            projectMediaModes=projectMediaModes.filter{available.contains($0.key)}
            if let previewProjectID,!new.contains(where:{$0.id==previewProjectID}) {closePreview()}
        }
        .overlay {
            if let project=previewProject, let file=document {
                GeometryReader { geometry in
                    ZStack {
                        Color.black.opacity(0.48).onTapGesture {closePreview()}
                        MaximisablePreview(container:geometry.size,initial:CGSize(width:850,height:850),minimum:CGSize(width:360,height:300),palette:palette,maximised:previewMaximised){
                            ProjectDocument(file:file,project:project,palette:palette,done:{closePreview()},openProject:openPreviewProject,query:previewQuery,changeEntry:previewChangeEntry,maximised:previewMaximised,toggleMaximise:togglePreviewMaximised)
                        }
                    }
                }
            } else if let project=previewProject, let requested=buildDetail {
                GeometryReader { geometry in
                    ZStack {
                        Color.black.opacity(0.48).onTapGesture {closePreview()}
                        MaximisablePreview(container:geometry.size,initial:CGSize(width:620,height:390),minimum:CGSize(width:330,height:240),palette:palette,maximised:previewMaximised){
                            VStack(alignment:.leading,spacing:12){
                                CentredPreviewHeader(maximised:previewMaximised,toggle:togglePreviewMaximised,done:{closePreview()}){
                                    Text("Build details").font(DashboardType.section)
                                } actions:{
                                    if let openPreviewProject {Button("Open project",action:openPreviewProject)}
                                }
                                Divider()
                                ScrollView{
                                    VStack(alignment:.leading,spacing:12){
                                        if let file=project.builds.first(where:{$0.id==requested.id}) {
                                            BuildCard(file:file,project:project,store:store,palette:palette)
                                            Text("Tested is your manual review marker for this specific local build, not an automated test result. Ordinary rebuilds are detected from bundle and key file metadata; it is not a content-integrity check.").font(DashboardType.caption).foregroundStyle(palette.muted)
                                        } else {
                                            Text("This build is no longer available.").foregroundStyle(palette.muted)
                                        }
                                    }.frame(maxWidth:.infinity,alignment:.leading)
                                }.frame(maxWidth:.infinity,maxHeight:.infinity)
                            }.padding(20).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                        }
                    }
                }
            } else if let project=previewProject, let session=gallery {
                GeometryReader { geometry in
                    ZStack {
                        Color.black.opacity(0.48).onTapGesture {closePreview()}
                        MaximisablePreview(container:geometry.size,initial:CGSize(width:1100,height:850),minimum:CGSize(width:360,height:300),palette:palette,maximised:previewMaximised){
                        VStack(spacing:10){
                            CentredPreviewHeader(maximised:previewMaximised,toggle:togglePreviewMaximised,done:{closePreview()}){
                                VStack(alignment:.leading,spacing:2) {
                                    Text(session.current.name).font(DashboardType.heading).lineLimit(1)
                                    Text(project.name+" · \(session.index+1) of \(session.items.count) previews").font(DashboardType.caption).foregroundStyle(palette.muted).lineLimit(2)
                                }
                            } actions:{
                                if let openPreviewProject {Button("Open project",action:openPreviewProject).controlSize(.small)}
                                Button("Open"){if ProjectScanner.safe(session.current.url,under:project.root){NSWorkspace.shared.open(session.current.url)}}.help("Open in default app")
                                Button("Reveal"){NSWorkspace.shared.activateFileViewerSelecting([session.current.url])}
                            }
                            HStack(spacing:6) {
                                Button{advanceGallery(-1)}label:{
                                    Image(systemName:"chevron.left").font(.title2.weight(.semibold)).frame(width:34,height:60)
                                }.buttonStyle(.borderless).disabled(session.items.count<2)
                                    .accessibilityLabel("Previous preview").help("Previous preview (Left Arrow)")
                                MediaPreview(file:session.current,root:project.root,close:{closePreview()})
                                    .id(session.current.id).frame(maxWidth:.infinity,maxHeight:.infinity)
                                Button{advanceGallery(1)}label:{
                                    Image(systemName:"chevron.right").font(.title2.weight(.semibold)).frame(width:34,height:60)
                                }.buttonStyle(.borderless).disabled(session.items.count<2)
                                    .accessibilityLabel("Next preview").help("Next preview (Right Arrow)")
                            }
                            Text("←  →  Browse previews   ·   Esc to close").font(DashboardType.caption).foregroundStyle(palette.muted)
                        }.padding(16).frame(maxWidth:.infinity,maxHeight:.infinity)
                            .font(DashboardType.body).foregroundStyle(palette.text)
                            .background(GalleryKeys(onStep:{advanceGallery($0)},onClose:{closePreview()}).allowsHitTesting(false))
                        }
                    }
                }
            }
        }
    }
    private func advanceGallery(_ step:Int) {
        // Read and advance the current state, never a file captured in an earlier render.
        guard var current=gallery else{return}
        current.advance(step)
        gallery=current
    }
    var header:some View {
        VStack(spacing:8) {
            GeometryReader { geometry in
                // Equal side columns keep the clock exactly centred, even with a back button.
                let clockWidth:CGFloat = 146
                let sideWidth=max(0,(geometry.size.width-clockWidth-18)/2)
                HStack(spacing:9){
                    HStack(spacing:6){
                        if project != nil {Button{closePreview();projectTabs.home()} label:{Image(systemName:"chevron.left")}.help("All projects").accessibilityLabel("All projects")}
                        VStack(alignment:.leading,spacing:2){
                            ViewThatFits(in:.horizontal) {
                                Text("Studio Dashboard").font(.system(size:22,weight:.bold,design:.rounded)).fixedSize(horizontal:true,vertical:false)
                                Text("Dashboard").font(.system(size:19,weight:.bold,design:.rounded)).lineLimit(1).minimumScaleFactor(0.75)
                            }
                            Text(project == nil ? "\(store.projects.count) projects · favourites first" : project!.name).font(DashboardType.caption).foregroundStyle(palette.muted).lineLimit(1)
                        }
                    }.frame(width:sideWidth,alignment:.leading)
                    TimelineView(.everyMinute){ ctx in
                        VStack(alignment:.center,spacing:2){
                            Text(ctx.date.formatted(.dateTime.hour().minute())).font(.system(size:palette.dark ? 17:19,weight:palette.dark ? .semibold:.bold,design:.monospaced)).monospacedDigit().foregroundStyle(palette.color(palette.dark ? 0xeeb45c:0x000000))
                            Text(ctx.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())).font(DashboardType.small).foregroundStyle(palette.color(palette.dark ? 0xb6a38d:0x786951)).lineLimit(1).minimumScaleFactor(0.8)
                        }.accessibilityLabel("Local date and time "+ctx.date.formatted(date:.complete,time:.shortened))
                    }.frame(width:clockWidth)
                    Menu {
                        Picker("Appearance",selection:Binding(get:{store.theme},set:{store.setTheme($0)})) {
                            ForEach(DashboardTheme.allCases,id:\.self){theme in
                                Label(theme == .auto ? "Auto (System)":theme.rawValue,systemImage:theme.symbol).tag(theme)
                            }
                        }.pickerStyle(.inline)
                    } label: {
                        Label(store.theme.rawValue,systemImage:store.theme.symbol)
                            .font(DashboardType.caption).lineLimit(1)
                    }.menuStyle(.borderlessButton).fixedSize()
                        .accessibilityLabel("Appearance: "+store.theme.rawValue)
                        .help("Choose Auto, Dark or Light appearance")
                        .frame(width:sideWidth,alignment:.trailing)
                }.frame(maxHeight:.infinity)
            }.frame(height:43)
            if !projectTabs.ids.isEmpty {projectTabStrip}
            if project == nil {
                HStack(spacing:8) {
                    Image(systemName:"magnifyingglass").foregroundStyle(palette.muted)
                    TextField("Search projects, files and documents",text:$search).textFieldStyle(.roundedBorder).font(DashboardType.body).controlSize(.large).focused($searchFocused)
                    if searching {Button{search=""}label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.borderless).accessibilityLabel("Clear search")}
                    Toggle("Include history",isOn:Binding(get:{store.includeHistory},set:{store.setHistory($0)})).toggleStyle(.checkbox).font(DashboardType.caption)
                }
                if !searching {
                    browseTabs
                }
            }
        }.padding(13)
    }

    // One lightweight tab strip over the shared store. Back returns home without
    // closing a tab; the x closes only that tab and releases its saved state.
    private var projectTabStrip:some View {
        HStack(spacing:6) {
            Button {
                closePreview();projectTabs.home()
            } label:{
                Label("Home",systemImage:"house").font(DashboardType.caption.weight(.medium))
                    .padding(.horizontal,9).frame(height:29)
                    .foregroundStyle(palette.text)
                    .background(selected == nil ? palette.text.opacity(0.14):Color.clear,in:RoundedRectangle(cornerRadius:6))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(selected == nil ? [.isSelected]:[]).help("Return to the main dashboard")
            Divider().frame(height:22)
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing:5) {
                        ForEach(projectTabs.ids,id:\.self){id in
                            if let p=store.projects.first(where:{$0.id==id}) {
                                HStack(spacing:4) {
                                    Button {goToProject(p)} label:{
                                        Label(p.name,systemImage:"folder").font(DashboardType.caption.weight(selected == id ? .semibold:.medium))
                                            .lineLimit(1).frame(maxWidth:180,alignment:.leading)
                                            .padding(.leading,8).frame(height:29).contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityLabel("Switch to "+p.name)
                                        .accessibilityAddTraits(selected == id ? [.isSelected]:[]).help(p.name)
                                    Button {
                                        if selected==id {closePreview()}
                                        projectTabs.close(id);projectMediaModes.removeValue(forKey:id)
                                    } label:{
                                        Image(systemName:"xmark").font(.system(size:10,weight:.semibold)).foregroundStyle(palette.muted)
                                            .frame(width:24,height:29).contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityLabel("Close "+p.name+" tab").help("Close tab")
                                }.background(selected == id ? palette.text.opacity(0.14):palette.paper.opacity(0.7),in:RoundedRectangle(cornerRadius:6))
                                    .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(selected == id ? palette.green.opacity(0.65):palette.line))
                                    .id(id)
                            }
                        }
                    }.padding(.vertical,1)
                }.scrollIndicators(.hidden)
                    .onChange(of:selected){_,id in if let id {reader.scrollTo(id,anchor:.trailing)}}
                    .onAppear{if let selected {reader.scrollTo(selected,anchor:.trailing)}}
            }
        }.padding(4).background(palette.card,in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(palette.line))
            .accessibilityElement(children:.contain).accessibilityLabel("Open projects")
    }

    private var projectSourcesMenu:some View {
        Menu {
            Toggle("Discover Codex projects",isOn:Binding(get:{store.autoDiscoverCodex},set:{store.setAutoDiscoverCodex($0)}))
            Button{store.addProjectFolder()}label:{Label("Add project folder…",systemImage:"folder.badge.plus")}
            Button{store.addProjectFolder(collection:true)}label:{Label("Add project collection…",systemImage:"folder.fill.badge.plus")}
            if !store.customFolders.isEmpty {
                Menu("Remove project folder") {
                    ForEach(store.customFolders,id:\.self){path in
                        Button(path){store.removeProjectFolder(path)}
                    }
                }
            }
            if !store.collectionFolders.isEmpty {
                Menu("Remove project collection") {
                    ForEach(store.collectionFolders,id:\.self){path in
                        Button(path){store.removeProjectFolder(path,collection:true)}
                    }
                }
            }
            Text(store.codexDiscoveryStatus)
            Text("Also discovers folders in ~/Projects")
        } label: {
            Label("Project folders",systemImage:"folder.badge.gearshape").font(DashboardType.caption)
        }.menuStyle(.borderlessButton).fixedSize()
            .help("Choose project discovery sources and optional custom folders")
    }

    private var browseTabs:some View {
        let count=store.reviewQueue.count
        return HStack(spacing:4){
            ForEach(HomeTab.allCases,id:\.self){item in
                let pending=item == .review && count>0
                let active=tab==item
                let amber=palette.color(0xeeb45c)
                let ink=palette.color(0x2f2113)
                Button{tab=item}label:{
                    HStack(spacing:5){
                        if pending {Image(systemName:"tray.full.fill").font(DashboardType.small.weight(.semibold))}
                        Text(item.rawValue).font(DashboardType.caption.weight(active || pending ? .semibold:.medium)).lineLimit(1).minimumScaleFactor(0.8)
                        if pending {
                            Text(count>99 ? "99+" : String(count)).font(DashboardType.small.weight(.bold)).monospacedDigit()
                                .padding(.horizontal,6).padding(.vertical,2).foregroundStyle(amber).background(ink,in:Capsule())
                        }
                    }.frame(maxWidth:.infinity,minHeight:30)
                        .padding(.horizontal,4)
                        .foregroundStyle(pending ? ink : palette.text)
                        .background(pending ? amber : active ? palette.text.opacity(0.14):Color.clear,in:RoundedRectangle(cornerRadius:7))
                        .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(active && pending ? ink.opacity(0.65):Color.clear,lineWidth:1.5))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(pending ? "Review, \(count) awaiting review":item.rawValue)
                    .accessibilityAddTraits(active ? [.isSelected]:[])
                    .help(pending ? "\(count) builds need your review":"Show "+item.rawValue.lowercased())
            }
        }.padding(3).frame(maxWidth:550).background(palette.card,in:RoundedRectangle(cornerRadius:10))
            .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(palette.line))
    }
    var searchResults:some View {
        VStack(alignment:.leading,spacing:9) {
            HStack {
                Text("Search results").font(DashboardType.heading)
                Spacer()
                if store.indexing || lastQuery != search {ProgressView().controlSize(.small);Text("Updating…").font(DashboardType.caption)}
                else {Text("\(hits.filter{store.includeHistory || $0.record.kind != .history}.count) matches").font(DashboardType.caption).foregroundStyle(palette.muted)}
            }
            if hits.isEmpty && !store.indexing && lastQuery==search {
                ContentUnavailableView("No matches",systemImage:"magnifyingglass",description:Text("Try another word or include history."))
            }
            LazyVStack(spacing:8){
                ForEach(hits.filter{store.includeHistory || $0.record.kind != .history}) { hit in
                    Button{openSearchHit(hit)}label:{
                        HStack(alignment:.top,spacing:10){
                            Image(systemName:hit.record.kind.symbol).foregroundStyle(palette.green).frame(width:25)
                            VStack(alignment:.leading,spacing:5){
                                Text(hit.record.title).font(DashboardType.heading)
                                Text(hit.record.kind.rawValue+" · "+hit.record.projectName+(hit.record.kind == .project ? "" : " · "+hit.record.relativePath)).font(DashboardType.caption).foregroundStyle(palette.muted).lineLimit(2)
                                if !hit.excerpt.isEmpty {Text(hit.excerpt).font(DashboardType.body).foregroundStyle(palette.muted).lineLimit(3)}
                            }.frame(maxWidth:.infinity,alignment:.leading)
                            Image(systemName:"chevron.right").foregroundStyle(palette.muted)
                        }.passiveCard(palette).contentShape(RoundedRectangle(cornerRadius:14))
                    }.buttonStyle(.plain).accessibilityLabel(hit.record.title+" in "+hit.record.projectName)
                }
            }
        }
    }
    func openSearchHit(_ hit:SearchHit) {
        guard let p=store.projects.first(where:{$0.id==hit.record.projectID}) else{return}
        openResult(project:p,kind:hit.record.kind,fileID:hit.record.file?.id,query:search)
    }
    /// Opening a file is a modal action, not navigation. Keep the underlying
    /// scroll view, filter, query, and selection alive until explicitly leaving.
    private func openResult(project p:LocalProject,kind:LocalSearchKind,fileID:String?,query:String="",changeEntry:Bool=false){
        closePreview()
        switch kind {
        case .project:goToProject(p)
        case .document,.history:
            if let file=p.documents.first(where:{$0.id==fileID}) {previewProjectID=p.id;previewQuery=query;previewChangeEntry=changeEntry;document=file}
        case .media:
            if let file=p.media.first(where:{$0.id==fileID}),let session=MediaSession(media:p.media,selected:file) {previewProjectID=p.id;gallery=session}
        case .build:
            if let file=p.builds.first(where:{$0.id==fileID}) {previewProjectID=p.id;buildDetail=file}
        }
    }

    func star(_ id:String,name:String)->some View {
        Button{store.toggleFavourite(id)}label:{
            Image(systemName:store.isFavourite(id) ? "star.fill":"star")
                .foregroundStyle(store.isFavourite(id) ? Color.orange:palette.muted)
                .frame(width:25,height:25).contentShape(Rectangle())
        }.buttonStyle(.borderless).accessibilityLabel((store.isFavourite(id) ? "Remove favourite ":"Add favourite ")+name)
            .help(store.isFavourite(id) ? "Remove from favourites":"Add to favourites")
    }
    private func changeBadge(_ count:Int?)->some View {
        HStack(spacing:6){
            Label(count.map{"\($0) new or changed"} ?? "New project",systemImage:"circle.fill")
            Image(systemName:"chevron.right").font(.caption2.weight(.semibold))
        }.font(DashboardType.caption.weight(.semibold)).foregroundStyle(palette.green)
            .padding(.horizontal,9).padding(.vertical,5)
            .background(palette.green.opacity(0.10),in:Capsule())
            .contentShape(Capsule())
    }
    func projectCard(_ p:LocalProject)->some View {
        let count=store.unread(p)
        // The primary button includes every pixel of the padded card. Separate
        // overlay buttons intercept only their own star/badge hit regions.
        return Button{goToProject(p)}label:{
            VStack(alignment:.leading,spacing:9){
                HStack{
                    Image(systemName:"folder.fill").font(.title2).foregroundStyle(palette.green)
                    Text(p.name).font(DashboardType.heading).lineLimit(2)
                    Spacer(minLength:2)
                    Color.clear.frame(width:25,height:25).accessibilityHidden(true)
                }
                Text((try? AttributedString(markdown:p.summary,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(p.summary)).font(DashboardType.body).lineLimit(4).foregroundStyle(palette.muted).multilineTextAlignment(.leading)
                Spacer(minLength:0)
                HStack{Label("\(p.documents.count) docs",systemImage:"doc.text");Label("\(p.builds.count) builds",systemImage:"shippingbox");Spacer();Image(systemName:"chevron.right").foregroundStyle(palette.muted)}.font(DashboardType.caption)
                if let date=p.modified{Text("Files updated "+date.formatted(date:.abbreviated,time:.shortened)).font(DashboardType.small).foregroundStyle(palette.muted)}
                if count != 0 {
                    changeBadge(count).hidden().accessibilityHidden(true)
                }
            }.frame(maxWidth:.infinity,minHeight:162,alignment:.topLeading)
                .passiveCard(palette).contentShape(RoundedRectangle(cornerRadius:14))
        }.buttonStyle(.plain).accessibilityLabel("Open "+p.name)
            .overlay(alignment:.topTrailing){
                star(p.id,name:p.name).padding(14)
            }
            .overlay(alignment:.bottomLeading){
                if count != 0 {
                    Button{goToProject(p,showChanges:true)}label:{changeBadge(count)}
                        .buttonStyle(.plain).help("Show changes in "+p.name).padding(14)
                }
            }
    }
    func openEntry(_ entry:RecentFile,changeEntry:Bool=false) {
        guard let p=store.projects.first(where:{$0.id==entry.projectID}) else{return}
        openResult(project:p,kind:entry.kind,fileID:entry.file.id,changeEntry:changeEntry)
    }
    func entryRow(_ entry:RecentFile,allowUnpin:Bool=false,thumbnail:Bool=false)->some View {
        Button{openEntry(entry)}label:{
                HStack(alignment:.top,spacing:12) {
                    if thumbnail && entry.kind == .media && ProjectScanner.imageExts.contains(entry.file.url.pathExtension.lowercased()),
                       let p=store.projects.first(where:{$0.id==entry.projectID}) {
                        PassiveThumbnail(file:entry.file,root:p.root,size:240).frame(width:86,height:54)
                            .background(palette.paper,in:RoundedRectangle(cornerRadius:6)).clipShape(RoundedRectangle(cornerRadius:6))
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName:entry.kind.symbol).foregroundStyle(palette.green).frame(width:24)
                    }
                    VStack(alignment:.leading,spacing:4){
                        Text(entry.file.name).font(DashboardType.subheading).lineLimit(2)
                        Text(entry.projectName+" · "+entry.kind.rawValue).font(DashboardType.caption).foregroundStyle(palette.muted)
                        Text(entry.file.modified.formatted(date:.abbreviated,time:.shortened)).font(DashboardType.caption).foregroundStyle(palette.muted)
                        if entry.kind == .build {
                            Label(store.reviewState(entry.file).rawValue,systemImage:store.reviewState(entry.file).symbol).font(DashboardType.caption).foregroundStyle(store.reviewState(entry.file) == .tested ? palette.green:palette.muted)
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    Image(systemName:"chevron.right").foregroundStyle(palette.muted)
                    if allowUnpin {Color.clear.frame(width:25,height:25).accessibilityHidden(true)}
                }.passiveCard(palette).contentShape(RoundedRectangle(cornerRadius:14))
        }.buttonStyle(.plain).accessibilityLabel(entry.file.name+" in "+entry.projectName)
            .overlay(alignment:.trailing){if allowUnpin {star(entry.file.id,name:entry.file.name).padding(14)}}
    }
    private func fileModePicker(_ label:String,selection:Binding<FileDisplayMode>)->some View {
        Picker(label,selection:selection){
            Label("List",systemImage:"list.bullet").tag(FileDisplayMode.list)
            Label("Gallery",systemImage:"square.grid.2x2").tag(FileDisplayMode.gallery)
        }.pickerStyle(.segmented).labelsHidden().frame(width:180)
            .accessibilityLabel(label).help("Switch between compact list and visual gallery")
    }
    private func compactEntryRow(_ entry:RecentFile,showProject:Bool=true)->some View {
        Button{openEntry(entry)}label:{
            HStack(spacing:10){
                Image(systemName:entry.kind.symbol).foregroundStyle(palette.green).frame(width:23)
                VStack(alignment:.leading,spacing:3){
                    Text(entry.file.name).font(DashboardType.subheading).lineLimit(1)
                    Text((showProject ? entry.projectName+" · "+entry.kind.rawValue+" · " : "")+entry.file.modified.formatted(date:.abbreviated,time:.shortened))
                        .font(DashboardType.caption).foregroundStyle(palette.muted).lineLimit(2)
                    if entry.kind == .build {
                        Label(store.reviewState(entry.file).rawValue,systemImage:store.reviewState(entry.file).symbol)
                            .font(DashboardType.caption).foregroundStyle(store.reviewState(entry.file) == .tested ? palette.green:palette.muted)
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
                Image(systemName:"chevron.right").font(.caption).foregroundStyle(palette.muted)
            }.padding(.horizontal,10).padding(.vertical,8)
                .background(palette.paper,in:RoundedRectangle(cornerRadius:8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(entry.file.name+" in "+entry.projectName)
            .help(entry.file.name)
    }
    private func recentGalleryCard(_ entry:RecentFile)->some View {
        Button{openEntry(entry)}label:{
            VStack(alignment:.leading,spacing:6){
                Group{
                    if entry.kind == .media,let p=store.projects.first(where:{$0.id==entry.projectID}) {
                        PassiveThumbnail(file:entry.file,root:p.root,size:450)
                    }else{
                        Image(systemName:entry.kind.symbol).font(.system(size:34,weight:.regular)).foregroundStyle(palette.green)
                            .frame(maxWidth:.infinity,maxHeight:.infinity)
                    }
                }.frame(height:112).background(palette.paper,in:RoundedRectangle(cornerRadius:8))
                    .clipShape(RoundedRectangle(cornerRadius:8)).accessibilityHidden(true)
                Text(entry.file.name).font(DashboardType.subheading).lineLimit(2,reservesSpace:true)
                Text(entry.projectName+" · "+entry.kind.rawValue).font(DashboardType.caption).foregroundStyle(palette.muted).lineLimit(1)
                Text(entry.file.modified.formatted(date:.abbreviated,time:.shortened)).font(DashboardType.small).foregroundStyle(palette.muted).lineLimit(1)
                if entry.kind == .build {
                    Label(store.reviewState(entry.file).rawValue,systemImage:store.reviewState(entry.file).symbol)
                        .font(DashboardType.caption).foregroundStyle(store.reviewState(entry.file) == .tested ? palette.green:palette.muted)
                }else{
                    Text(" ").font(DashboardType.caption).accessibilityHidden(true)
                }
            }.frame(maxWidth:.infinity,alignment:.leading).passiveCard(palette)
                .contentShape(RoundedRectangle(cornerRadius:14))
        }.buttonStyle(.plain).accessibilityLabel(entry.file.name+" in "+entry.projectName)
            .help(entry.file.name)
    }
    var recentView:some View {
        VStack(alignment:.leading,spacing:12){
            HStack {
                Text("Recent activity").font(DashboardType.section)
                Spacer(minLength:4)
                fileModePicker("Recent activity view",selection:$recentMode)
            }
            Text("Latest file changes across your projects. Based on saved file timestamps, not agent activity or a historical log.").font(DashboardType.body).foregroundStyle(palette.muted)
            Picker("Filter",selection:$recentFilter){
                ForEach(["All","Documents","Builds","Media"],id:\.self){Text($0).tag($0)}
            }.pickerStyle(.segmented).labelsHidden()
            if visibleRecent.isEmpty {ContentUnavailableView("No matching activity",systemImage:"clock")}
            if recentMode == .list {
                // Compact rows are metadata-only; visual thumbnails are loaded on demand in Gallery.
                LazyVStack(spacing:5){
                    ForEach(visibleRecent){entry in compactEntryRow(entry)}
                }
            }else{
                LazyVGrid(columns:[GridItem(.adaptive(minimum:170),spacing:12)],spacing:12){
                    ForEach(visibleRecent){entry in recentGalleryCard(entry)}
                }
            }
        }
    }

    var reviewView:some View {
        let all=store.reviewQueue
        let available=store.projects
        let active=available.contains(where:{$0.id==reviewProjectID}) ? reviewProjectID : nil
        let queue=all.filter{active==nil || $0.projectID==active}
        let counts=Dictionary(grouping:all,by:\.projectID).mapValues(\.count)
        let ids=queue.map(\.projectID).reduce(into:[String]()){if !$0.contains($1){$0.append($1)}}
        return VStack(alignment:.leading,spacing:12){
            Text("Build review queue").font(DashboardType.section)
            Text("Builds not marked tested, or changed since your last test. Only your explicit test marks clear this list.").foregroundStyle(palette.muted)
            HStack(spacing:8){
                Picker("Project",selection:Binding<String?>(get:{active},set:{reviewProjectID=$0})){
                    Text("All projects (\(all.count))").tag(String?.none)
                    ForEach(available){p in
                        Text(p.name+" (\(counts[p.id,default:0]))").tag(Optional(p.id))
                    }
                }.pickerStyle(.menu).frame(maxWidth:290)
                    .accessibilityLabel("Review project filter")
                Spacer(minLength:4)
                Text("\(queue.count) awaiting review").font(DashboardType.caption).foregroundStyle(palette.muted)
            }
            if queue.isEmpty {
                ContentUnavailableView("No builds awaiting review",systemImage:"checkmark.circle",description:Text(active == nil ? "All currently discovered builds have been marked tested." : "No builds in this project are awaiting review."))
            }
            ForEach(ids,id:\.self){id in
                if let p=store.projects.first(where:{$0.id==id}) {
                    VStack(alignment:.leading,spacing:8){
                        HStack {
                            Text(p.name).font(DashboardType.heading)
                            Spacer()
                            Button("Open project"){goToProject(p)}
                        }
                        ForEach(queue.filter{$0.projectID==id}){entry in entryRow(entry)}
                        let clips=p.media.filter{ProjectScanner.videoExts.contains($0.url.pathExtension.lowercased()) || UTType(filenameExtension:$0.url.pathExtension)?.conforms(to:.movie)==true}.prefix(3)
                        if !clips.isEmpty {
                            Text("Recent project clips").font(DashboardType.subheading)
                            Text("These are from the project; a clip may not match a particular build.").font(DashboardType.caption).foregroundStyle(palette.muted)
                            ForEach(Array(clips)){file in
                                entryRow(RecentFile(projectID:p.id,projectName:p.name,file:file,kind:.media))
                            }
                        }
                    }.padding(12).background(palette.card,in:RoundedRectangle(cornerRadius:14)).overlay(RoundedRectangle(cornerRadius:14).strokeBorder(palette.line))
                }
            }
        }.onChange(of:available.map(\.id)){_,ids in
            if let reviewProjectID,!ids.contains(reviewProjectID){self.reviewProjectID=nil}
        }.onAppear{
            if let reviewProjectID,!available.contains(where:{$0.id==reviewProjectID}){self.reviewProjectID=nil}
        }
    }
    var favouritesView:some View {
        VStack(alignment:.leading,spacing:12){
            Text("Favourites").font(DashboardType.section)
            Text("Star a project or document to keep it close. Favourites are saved on this Mac.").foregroundStyle(palette.muted)
            let pins=shown.filter{store.isFavourite($0.id)}
            if pins.isEmpty && favouriteFiles.isEmpty {ContentUnavailableView("No favourites yet",systemImage:"star",description:Text("Use the star next to any project or document."))}
            if !pins.isEmpty {
                Text("Projects").font(DashboardType.heading)
                LazyVGrid(columns:[GridItem(.adaptive(minimum:280),spacing:12)],spacing:12){ForEach(pins){projectCard($0)}}
            }
            if !favouriteFiles.isEmpty {
                Text("Documents").font(DashboardType.heading)
                LazyVStack(spacing:8){ForEach(favouriteFiles){entryRow($0,allowUnpin:true)}}
            }
        }
    }
    // One shared list: the card badge opens it expanded; a normal project visit
    // shows a compact preview. Nothing is acknowledged just by navigation.
    private func changesPanel(_ p:LocalProject)->some View {
        let changes=store.changeList(p)
        let added=changes.filter{$0.kind == .new}.count
        let updated=changes.count-added
        let displayed=changesExpanded ? changes:Array(changes.prefix(3))
        return VStack(alignment:.leading,spacing:10){
            HStack(alignment:.top){
                VStack(alignment:.leading,spacing:4){
                    Label(store.unread(p)==nil ? "New project":"Changes since last review",systemImage:"clock.arrow.circlepath")
                        .font(DashboardType.heading).foregroundStyle(palette.green)
                    Text("\(added) new · \(updated) updated").font(DashboardType.caption).foregroundStyle(palette.muted)
                }
                Spacer(minLength:4)
                Button("Mark all as seen"){
                    store.markChangesSeen(p);changesExpanded=false
                }.controlSize(.small).help("Clear this project's new and updated file badges")
            }
            if changes.isEmpty {
                Text("No recognised files yet.").font(DashboardType.caption).foregroundStyle(palette.muted)
            }
            LazyVStack(alignment:.leading,spacing:6){
                ForEach(displayed){change in
                    let entry=change.entry
                    Button{openEntry(entry,changeEntry:change.opensGitChanges)}label:{
                        HStack(alignment:.center,spacing:9){
                            Image(systemName:entry.kind.symbol).foregroundStyle(palette.green).frame(width:20)
                            VStack(alignment:.leading,spacing:2){
                                Text(entry.file.name).font(DashboardType.subheading).lineLimit(2)
                                Text(entry.kind.rawValue+" · "+entry.file.modified.formatted(date:.abbreviated,time:.shortened))
                                    .font(DashboardType.caption).foregroundStyle(palette.muted)
                            }.frame(maxWidth:.infinity,alignment:.leading)
                            Text(change.kind.rawValue).font(DashboardType.caption.weight(.semibold))
                                .foregroundStyle(change.kind == .new ? palette.green:palette.muted)
                                .padding(.horizontal,7).padding(.vertical,3)
                                .background(palette.green.opacity(0.09),in:Capsule())
                            Image(systemName:"chevron.right").font(.caption).foregroundStyle(palette.muted)
                        }.padding(.vertical,4).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(change.kind.rawValue+" "+entry.file.name)
                        .help(change.opensGitChanges ? "Open this document’s Git changes" : "Open file")
                }
            }
            if changes.count>3 {
                Button{
                    changesExpanded.toggle()
                }label:{
                    Label(changesExpanded ? "Show fewer":"Show all \(changes.count) changes",systemImage:changesExpanded ? "chevron.up":"chevron.down")
                        .font(DashboardType.caption.weight(.semibold)).foregroundStyle(palette.green)
                }.buttonStyle(.plain)
            }
        }.frame(maxWidth:.infinity,alignment:.leading).passiveCard(palette)
    }
    func detail(_ p:LocalProject)->some View {
        LazyVStack(alignment:.leading,spacing:15){
            HStack{
                VStack(alignment:.leading,spacing:4){
                    Text(p.name).font(DashboardType.title)
                    Text(p.root.path).font(DashboardType.caption).foregroundStyle(palette.muted).textSelection(.enabled)
                }
                Spacer()
                star(p.id,name:p.name)
                Button("Open folder"){NSWorkspace.shared.open(p.root)}
            }
            if store.unread(p) != 0 {
                changesPanel(p)
            }
            if let git=p.git {
                VStack(alignment:.leading,spacing:4){
                    Label(git.label,systemImage:"arrow.triangle.branch").font(DashboardType.subheading)
                    Text("Git checked "+git.checked.formatted(date:.abbreviated,time:.shortened)+" · updates automatically").font(DashboardType.caption).foregroundStyle(palette.muted)
                }.frame(maxWidth:.infinity,alignment:.leading).passiveCard(palette)
            }
            VStack(alignment:.leading,spacing:8){
                Label("Current status & next step",systemImage:"list.bullet.clipboard").font(DashboardType.heading)
                Text((try? AttributedString(markdown:p.summary,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(p.summary)).font(DashboardType.body).textSelection(.enabled)
                if let status=p.status{Button("Read complete status"){document=status}}
            }.frame(maxWidth:.infinity,alignment:.leading).passiveCard(palette)
            VStack(alignment:.leading,spacing:10){
                Label("Project documents",systemImage:"doc.text").font(DashboardType.heading)
                if p.documents.isEmpty{Text("No recognised project documents.").foregroundStyle(palette.muted)}
                ForEach(p.documents){file in
                    Button{document=file}label:{
                        HStack{
                            Label(file.prettyName,systemImage:file.name.uppercased()=="HISTORY.MD" ? "clock.arrow.circlepath":"doc.text")
                            Spacer(minLength:4)
                            Text(file.modified.formatted(date:.abbreviated,time:.shortened)).font(DashboardType.caption).foregroundStyle(palette.muted)
                            Color.clear.frame(width:60,height:25).accessibilityHidden(true)
                        }.padding(.vertical,3).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Open "+file.prettyName)
                        .overlay(alignment:.trailing){
                            HStack(spacing:6){
                                star(file.id,name:file.name)
                                Button{NSWorkspace.shared.activateFileViewerSelecting([file.url])}label:{
                                    Image(systemName:"folder").frame(width:25,height:25).contentShape(Rectangle())
                                }.buttonStyle(.borderless).help("Reveal in Finder")
                            }
                        }
                }
            }.frame(maxWidth:.infinity,alignment:.leading).passiveCard(palette)
            VStack(alignment:.leading,spacing:10){
                Label("Builds & deliverables",systemImage:"shippingbox").font(DashboardType.heading)
                if p.builds.isEmpty{Text("No app or package found in the project or standard build folders.").foregroundStyle(palette.muted)}
                ForEach(p.builds){file in
                    BuildCard(file:file,project:p,store:store,palette:palette)
                }
            }.frame(maxWidth:.infinity,alignment:.leading).passiveCard(palette)
            VStack(alignment:.leading,spacing:10){
                ViewThatFits(in:.horizontal){
                    HStack{
                        Label("Recent media & previews",systemImage:"photo.on.rectangle").font(DashboardType.heading).fixedSize(horizontal:true,vertical:false)
                        Spacer(minLength:4)
                        fileModePicker("Project media view",selection:Binding(get:{projectMediaModes[p.id] ?? .gallery},set:{projectMediaModes[p.id]=$0}))
                    }
                    VStack(alignment:.leading,spacing:6){
                        Label("Recent media & previews",systemImage:"photo.on.rectangle").font(DashboardType.heading)
                        fileModePicker("Project media view",selection:Binding(get:{projectMediaModes[p.id] ?? .gallery},set:{projectMediaModes[p.id]=$0}))
                    }
                }
                if p.media.isEmpty{Text("No previews found in standard preview folders.").foregroundStyle(palette.muted)}
                if projectMediaModes[p.id] == .list {
                    LazyVStack(spacing:5){
                        ForEach(p.media){file in
                            compactEntryRow(RecentFile(projectID:p.id,projectName:p.name,file:file,kind:.media),showProject:false)
                        }
                    }
                }else{
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:140),spacing:10)],spacing:12){
                        ForEach(p.media){file in
                            Button {
                                gallery=MediaSession(media:p.media,selected:file)
                            }label:{
                                VStack(alignment:.leading,spacing:4){
                                    PassiveThumbnail(file:file,root:p.root,size:450).frame(height:95).background(palette.paper,in:RoundedRectangle(cornerRadius:8)).clipShape(RoundedRectangle(cornerRadius:8))
                                    Text(file.name).font(DashboardType.caption).lineLimit(1)
                                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).help(file.url.lastPathComponent)
                        }
                    }
                }
            }.frame(maxWidth:.infinity,alignment:.leading).passiveCard(palette)
        }
    }
}

struct BuildCard:View {
    let file:LocalFile
    let project:LocalProject
    @ObservedObject var store:PassiveStore
    let palette:PassivePalette
    @PassiveState private var size:Int64?
    @PassiveState private var loading=true
    private var review:BuildReviewState {store.reviewState(file)}
    var body:some View {
        VStack(alignment:.leading,spacing:7) {
            Label(file.name,systemImage:file.url.pathExtension.lowercased()=="app" ? "app.dashed":"archivebox")
                .font(DashboardType.subheading).textSelection(.enabled)
            Text(file.url.path.replacingOccurrences(of:project.root.path+"/",with:"")).font(DashboardType.caption).foregroundStyle(palette.muted).textSelection(.enabled)
            Text((file.build?.label ?? "Version not supplied")+" · "+file.modified.formatted(date:.abbreviated,time:.shortened))
                .font(DashboardType.caption).foregroundStyle(palette.muted)
            Text(size.map{ByteCountFormatter.string(fromByteCount:$0,countStyle:.file)} ?? (loading ? "Calculating size…" : "Size unavailable")).font(DashboardType.caption).foregroundStyle(palette.muted)
            Label(review.rawValue,systemImage:review.symbol).font(DashboardType.caption.weight(.medium))
                .foregroundStyle(review == .tested ? palette.green:review == .changed ? Color.orange:palette.muted)
            if let marked=store.preferences.reviews[file.id] {
                Text("Last marked "+marked.tested.formatted(date:.abbreviated,time:.shortened)).font(DashboardType.small).foregroundStyle(palette.muted)
            }
            ViewThatFits(in:.horizontal){
                HStack(spacing:8){actions}
                VStack(alignment:.leading,spacing:6){actions}
            }
        }.frame(maxWidth:.infinity,alignment:.leading).padding(10)
            .background(palette.paper,in:RoundedRectangle(cornerRadius:9))
            .task(id:file) {
                size=nil;loading=true
                let value=await BuildSizeCache.shared.size(file,root:project.root)
                if !Task.isCancelled {size=value;loading=false}
            }
    }
    @ViewBuilder var actions:some View {
        if review != .tested {
            Button("Mark tested"){store.markTested(file)}.help("Record that you personally tested this build")
        } else {
            Button("Clear tested mark"){store.clearTested(file)}
        }
        Button("Reveal"){NSWorkspace.shared.activateFileViewerSelecting([file.url])}
    }
}

@main struct PassiveDashboard:App {
    @StateObject private var store=PassiveStore()
    init(){
        if let flag=CommandLine.arguments.firstIndex(of:"--render-preview"),CommandLine.arguments.count>flag+1 {
            do {try renderPassivePreviews(to:URL(fileURLWithPath:CommandLine.arguments[flag+1],isDirectory:true));exit(0)}
            catch {print("Preview fail: \(error)");exit(1)}
        }
        if CommandLine.arguments.contains("--inspect") {
            let preferences=DashboardPreferences.load()
            let locations=ProjectDiscovery.discover(container:ProjectScanner.defaultRoot,auto:preferences.discoverCodex ?? true,custom:preferences.customProjectPaths ?? [],collections:preferences.projectCollectionPaths ?? [])
            let projects=ProjectScanner.scanLocations(locations,checkGit:true)
            for p in projects {print("\(p.name) | documents=\(p.documents.map(\.name).joined(separator:",")) | builds=\(p.builds.count) | media=\(p.media.count) | \(p.git?.label ?? "No Git repository")")}
            exit(projects.isEmpty ? 1:0)
        }
        if CommandLine.arguments.contains("--self-test") {
            do { try PassiveChecks.run(); print("PASS: passive project scanner");exit(0) }
            catch {print("FAIL: \(error)");exit(1)}
        }
    }
    var body:some Scene {
        WindowGroup{PassiveHome(store:store).environment(\.colorScheme,store.resolvedScheme)}.defaultSize(width:900,height:720)
    }
}


@MainActor func renderPassivePreviews(to directory:URL)throws {
    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
    let store=PassiveStore()
    store.projects=ProjectScanner.scanLocations(ProjectDiscovery.discover(container:store.root,auto:store.autoDiscoverCodex,custom:store.customFolders,collections:store.collectionFolders),checkGit:true)
    store.lastRefresh=Date()
    guard let first=store.projects.first else{throw PassiveChecks.Failure(description:"no local projects")}
    for (name,selected,width,height) in [("overview",nil as String?,900,720),("farm",first.id,900,720),("compact",first.id,465,680)] {
        let renderer=ImageRenderer(content:PassiveHome(store:store,initialProject:selected,autoRefresh:false)
            .environment(\.colorScheme,.dark).frame(width:CGFloat(width),height:CGFloat(height)))
        renderer.scale=1
        guard let image=renderer.cgImage else{throw PassiveChecks.Failure(description:"render unavailable")}
        let rep=NSBitmapImageRep(cgImage:image)
        guard let png=rep.representation(using:.png,properties:[:]) else{throw PassiveChecks.Failure(description:"PNG unavailable")}
        try png.write(to:directory.appendingPathComponent(name+".png"))
        print(name,rep.pixelsWide,rep.pixelsHigh)
    }
}
