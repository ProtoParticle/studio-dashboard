import SwiftUI
import AppKit
import ImageIO
import AVKit
import Quartz
import QuartzCore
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
    private let legacyRailPinned=DashboardTabSession.load().railPinned
    var theme:DashboardTheme {preferences.theme ?? .auto}
    var restoresSession:Bool {preferences.restoresSession}
    var smoothWheelEnabled:Bool {preferences.smoothWheelEnabled}
    var railPinned:Bool {preferences.resolvedRailPinned(legacy:legacyRailPinned)}
    func setRestoresSession(_ value:Bool) {
        guard value != restoresSession else{return}
        preferences.restoreSessionOnLaunch=value;preferences.save()
    }
    func setSmoothWheelEnabled(_ value:Bool) {
        guard value != smoothWheelEnabled else{return}
        preferences.smoothMouseWheel=value;preferences.save()
    }
    func setRailPinned(_ value:Bool) {
        guard value != railPinned else{return}
        preferences.pinTabRail=value;preferences.save()
    }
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
        guard theme != self.theme else{return}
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
    // Small, local-only icon overrides live in the existing app preferences.
    // Never create files in project folders or ask agents to generate artwork.
    @Published private(set) var projectIconOverrides = UserDefaults.standard.dictionary(forKey:"projectIcons.v1") as? [String:String] ?? [:]
    func projectIconOverride(_ id:String)->Data? {
        guard let encoded=projectIconOverrides[id],encoded.count<512*1024 else{return nil}
        return Data(base64Encoded:encoded)
    }
    func chooseProjectIcon(_ project:LocalProject){
        let panel=NSOpenPanel()
        panel.title="Choose an icon for "+project.name
        panel.message="A small copy is saved in Dashboard preferences; the original stays untouched."
        panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
        panel.allowedContentTypes=["png","jpg","jpeg","icns","svg","webp","tiff","ico"].compactMap{UTType(filenameExtension:$0)}
        guard panel.runModal() == .OK,let url=panel.url else{return}
        guard let values=try? url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey]),values.isRegularFile==true,(values.fileSize ?? Int.max)<=16*1024*1024,
              let png=DashboardProjectIcons.smallPNG(url) else {
            let alert=NSAlert();alert.messageText="Could not use that image";alert.informativeText="Choose a supported local image under 16 MB.";alert.runModal();return
        }
        projectIconOverrides[project.id]=png.base64EncodedString()
        UserDefaults.standard.set(projectIconOverrides,forKey:"projectIcons.v1")
    }
    func resetProjectIcon(_ id:String){
        projectIconOverrides.removeValue(forKey:id)
        UserDefaults.standard.set(projectIconOverrides,forKey:"projectIcons.v1")
    }
    func isFavourite(_ id:String)->Bool {preferences.favouriteIDs.contains(id)}
    func toggleFavourite(_ id:String){preferences.toggle(id);preferences.save()}
    func markTested(_ file:LocalFile){preferences.mark(file);preferences.save()}
    func clearTested(_ file:LocalFile){preferences.reviews.removeValue(forKey:file.id);preferences.save()}
    func reviewState(_ file:LocalFile)->BuildReviewState {preferences.state(file)}
    let reviewSnapshots=ReviewSnapshotStore()
    @Published private(set) var snapshotBootstrapping=false
    @Published private(set) var reviewingProjects=Set<String>()
    @Published private(set) var reviewingFiles=[String:String]()
    @Published private(set) var clearingSnapshots=false
    var snapshotsBusy:Bool {snapshotBootstrapping || !reviewingProjects.isEmpty || clearingSnapshots}
    func reviewVisit(_ project:LocalProject)->ProjectVisit? {preferences.visits?[project.id]}
    private func initializeReviewSnapshots(_ projects:[LocalProject]) {
        guard !projects.isEmpty else{return}
        if preferences.visits==nil {preferences.initializeVisits(projects);preferences.save()}
        guard preferences.reviewSnapshotSchema==nil,!snapshotBootstrapping else{return}
        // One bounded migration only. Seed documents that still match their old
        // review metadata; don't invent a baseline for already-updated files.
        let visits=preferences.visits ?? [:]
        let candidates=projects.sorted{($0.modified ?? .distantPast)>($1.modified ?? .distantPast)}
        let snapshots=reviewSnapshots
        snapshotBootstrapping=true
        Task {
            await Task.detached(priority:.utility) {
                var remaining=ReviewSnapshotStore.storageLimit,slots=ReviewSnapshotStore.maximumEntries
                for project in candidates {
                    guard let visit=visits[project.id] else{continue}
                    let eligible=project.documents.filter{$0.name.uppercased() != "HISTORY.MD" && $0.bytes<=ReviewSnapshotStore.documentLimit && visit.files[ProjectVisit.key($0,in:project)]==ProjectVisit.fingerprint($0)}
                    let bytes=eligible.reduce(0){$0+$1.bytes+1024}
                    guard bytes<=remaining,eligible.count<=slots else{continue}
                    snapshots.capture(project,visit:visit)
                    remaining-=bytes;slots-=eligible.count
                    if slots<=0 || remaining<=0{break}
                }
            }.value
            preferences.reviewSnapshotSchema=1;preferences.save();snapshotBootstrapping=false
        }
    }
    func markChangesSeen(_ project:LocalProject) {
        guard !snapshotBootstrapping,!clearingSnapshots,!reviewingProjects.contains(project.id) else{return}
        let visit=ProjectVisit(date:Date(),files:ProjectVisit.current(project)),snapshots=reviewSnapshots
        reviewingProjects.insert(project.id)
        Task {
            // A document modified during capture remains changed against this
            // exact acknowledgement, and we never attach stale bytes to it.
            _ = await Task.detached(priority:.utility){snapshots.capture(project,visit:visit)}.value
            preferences.view(project,at:visit.date);preferences.reviewSnapshotSchema=1;preferences.save()
            reviewingProjects.remove(project.id)
        }
    }
    func canReview(_ file:LocalFile,in project:LocalProject)->Bool {preferences.canReview(file,in:project)}
    func needsReview(_ file:LocalFile,in project:LocalProject)->Bool {preferences.needsReview(file,in:project)}
    func markFileSeen(_ file:LocalFile,in project:LocalProject) {
        guard !snapshotBootstrapping,!clearingSnapshots,!reviewingProjects.contains(project.id) else{return}
        let date=Date()
        var candidate=preferences
        guard candidate.view(file,in:project,at:date),let visit=candidate.visits?[project.id] else{return}
        let snapshots=reviewSnapshots
        reviewingProjects.insert(project.id);reviewingFiles[project.id]=file.id
        Task {
            // Only this file's eligible text snapshot is touched. Metadata is the
            // exact viewed revision, so a concurrent edit becomes pending again.
            _ = await Task.detached(priority:.utility){snapshots.capture(project,visit:visit,only:file.id)}.value
            preferences.view(file,in:project,at:date);preferences.reviewSnapshotSchema=1;preferences.save()
            reviewingFiles.removeValue(forKey:project.id);reviewingProjects.remove(project.id)
        }
    }
    func clearReviewSnapshots() {
        guard !snapshotsBusy else{return}
        clearingSnapshots=true
        let snapshots=reviewSnapshots
        Task {
            await Task.detached(priority:.utility){snapshots.clear()}.value
            clearingSnapshots=false
        }
    }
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
    private let fixtureOnly:Bool
    init(root:URL=ProjectScanner.defaultRoot,fixtureOnly:Bool=false) { self.root=root;self.fixtureOnly=fixtureOnly }
    #if DASHBOARD_TEST_BUILD
    func loadRailFixture() {
        let sources=ProjectDiscovery.discover(container:root,auto:false,custom:customFolders,collections:collectionFolders)
        projects=ProjectScanner.scanLocations(sources)
        recent=RecentFile.entries(projects)
        initializeReviewSnapshots(projects)
        lastRefresh=Date()
        codexDiscoveryStatus="Test fixture · registry not read"
    }
    #endif
    var autoDiscoverCodex:Bool {preferences.discoverCodex ?? true}
    var customFolders:[String] {preferences.customProjectPaths ?? []}
    var collectionFolders:[String] {preferences.projectCollectionPaths ?? []}
    func setAutoDiscoverCodex(_ on:Bool) {
        guard autoDiscoverCodex != on else{return}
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
        #if DASHBOARD_TEST_BUILD
        if fixtureOnly {loadRailFixture();return}
        #endif
        syncSystemAppearance()
        guard !refreshing else {refreshPending=true;return}
        refreshing=true
        if git {lastGitRefresh=Date()}
        let previous=projects
        Task {
            let found=await discovery()
            let result=await Task.detached(priority:.utility){ProjectScanner.scanLocations(found.locations,previous:previous,checkGit:git)}.value
            currentLocations=found.locations;currentCollectionRoots=found.collections;synchronizeWatchers(found.locations,collections:found.collections)
            initializeReviewSnapshots(result)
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
    let changeEntry:Bool
    @PassiveState private var selectedHunk:Int? = nil
    @PassiveState private var diffOutline:LocalGitChanges.Outline? = nil
    @PassiveState private var gitChanges:LocalGitChanges.Result? = nil
    @PassiveState private var changeRefresh=0
    private enum ComparisonBasis:String,CaseIterable {case review="Since last review",working="Git: Working vs HEAD",latest="Git: Latest commit"}
    @PassiveState private var comparisonBasis=ComparisonBasis.review
    let reviewVisit:ProjectVisit?
    let reviewSnapshots:ReviewSnapshotStore
    let markSeen:(()->Void)?
    let seen:Bool
    let savingReview:Bool
    let reviewDisabled:Bool
    private struct ComparisonInput:Equatable {let basis:ComparisonBasis;let refresh:Int;let file:LocalFile;let visit:ProjectVisit?}
    private var comparisonInput:ComparisonInput {ComparisonInput(basis:comparisonBasis,refresh:changeRefresh,file:file,visit:reviewVisit)}
    private struct DocumentLoad:Equatable {let file:LocalFile;let needed:Bool}
    private struct FindInput:Equatable {let query:String;let revision:Int}
    private var findInput:FindInput {FindInput(query:findQuery,revision:documentRevision)}
    init(file:LocalFile,project:LocalProject,palette:PassivePalette,done:@escaping ()->Void,openProject:(()->Void)?=nil,query:String="",changeEntry:Bool=false,reviewVisit:ProjectVisit?=nil,reviewSnapshots:ReviewSnapshotStore=ReviewSnapshotStore(),markSeen:(()->Void)?=nil,seen:Bool=false,savingReview:Bool=false,reviewDisabled:Bool=false,maximised:Bool=false,toggleMaximise:@escaping ()->Void={}){
        self.file=file;self.project=project;self.palette=palette;self.done=done;self.openProject=openProject
        self.changeEntry=changeEntry;self.reviewVisit=reviewVisit;self.reviewSnapshots=reviewSnapshots;self.markSeen=markSeen;self.seen=seen;self.savingReview=savingReview;self.reviewDisabled=reviewDisabled;self.maximised=maximised;self.toggleMaximise=toggleMaximise
        _showingChanges=PassiveState(wrappedValue:changeEntry)
        _hasOpenedDocument=PassiveState(wrappedValue:!changeEntry)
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
            ViewThatFits(in:.horizontal) {
                Picker("Compare",selection:$comparisonBasis){
                    ForEach(ComparisonBasis.allCases,id:\.self){basis in Text(basis.rawValue).tag(basis)}
                }.pickerStyle(.segmented).labelsHidden().fixedSize(horizontal:true,vertical:false).accessibilityLabel("Comparison basis")
                Picker("Compare",selection:$comparisonBasis){
                    ForEach(ComparisonBasis.allCases,id:\.self){basis in Text(basis.rawValue).tag(basis)}
                }.pickerStyle(.menu).accessibilityLabel("Comparison basis")
            }
            HStack(spacing:8) {
                VStack(alignment:.leading,spacing:2) {
                    switch comparisonBasis {
                    case .review:
                        Text("Current document vs. last review").font(DashboardType.subheading)
                        if let reviewed=reviewVisit?.reviewedAt(file,in:project) {Text("Reviewed "+reviewed.formatted(date:.abbreviated,time:.shortened)).font(DashboardType.caption).foregroundStyle(palette.muted)}
                        else {Text("No previous review recorded.").font(DashboardType.caption).foregroundStyle(palette.muted)}
                    case .working:
                        Text("Working file vs. HEAD").font(DashboardType.subheading)
                        Text("Includes staged and unstaged edits.").font(DashboardType.caption).foregroundStyle(palette.muted)
                    case .latest:
                        Text("Latest commit vs. its first parent").font(DashboardType.subheading)
                        Text("Latest commit affecting this path. Renamed paths appear as additions.").font(DashboardType.caption).foregroundStyle(palette.muted)
                        if case .committed(let id,_) = gitChanges {Text("Commit "+id).font(DashboardType.caption.monospacedDigit()).foregroundStyle(palette.muted)}
                    }
                }
                Spacer(minLength:4)
                Button("Refresh"){resetChanges();changeRefresh+=1}.help("Reread the selected comparison").disabled(gitChanges==nil)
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
                    let title:String = [.clean,.noTextChanges,.reviewUnchanged,.emptyAddition].contains(gitChanges) ? "No text changes" : "Comparison unavailable"
                    ContentUnavailableView(title,systemImage:"doc.text.magnifyingglass",description:Text(gitChanges.explanation))
                }
              } else {ProgressView("Reading comparison…")}
            }
            // All states occupy the same remainder of the preview. The next mode
            // or an empty diff must not collapse the stack to its intrinsic size.
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.center)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .task(id:comparisonInput) {
            let request=comparisonInput,root=project.root,project=project,snapshots=reviewSnapshots
            resetChanges()
            let work=Task.detached(priority:.utility) {
                switch request.basis {
                case .review:return snapshots.compare(request.file,project:project,visit:request.visit)
                case .working:return LocalGitChanges.load(request.file,under:root,basis:.working)
                case .latest:return LocalGitChanges.load(request.file,under:root,basis:.latestCommit)
                }
            }
            let result=await work.value
            guard !Task.isCancelled,comparisonInput==request else{return}
            diffOutline=result.lines.map(LocalGitChanges.Outline.init);gitChanges=result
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

            HStack(spacing:8) {
                Button(showingChanges ? "Show document" : "Show changes") {
                    showingChanges.toggle()
                    if !showingChanges {hasOpenedDocument=true;resetChanges()}
                }.help("Compare with your last review or Git history")
                Spacer(minLength:4)
                if let markSeen {
                    FileSeenButton(fileName:file.name,seen:seen,saving:savingReview,disabled:reviewDisabled,palette:palette,action:markSeen)
                }
            }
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

/// Explicit acknowledgement; never implicitly marks a build tested.
private struct FileSeenButton:View {
    let fileName:String
    let seen:Bool
    let saving:Bool
    let disabled:Bool
    let palette:PassivePalette
    let action:()->Void
    var body:some View {
        if seen {
            Label("Seen",systemImage:"checkmark.circle.fill")
                .font(DashboardType.caption.weight(.semibold)).foregroundStyle(palette.green)
                .accessibilityLabel(fileName+" marked as seen")
        } else {
            Button(saving ? "Saving…" : "Mark as seen",action:action)
                .controlSize(.small).disabled(disabled || saving)
                .accessibilityLabel((saving ? "Saving review of ": "Mark as seen: ")+fileName)
                .help("Acknowledge only this file; leave other changes and build test marks untouched")
        }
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
private struct DashboardScrollJump:Equatable {
    let offset:CGFloat
    let token=UUID()
}
private struct RememberedProjectScroll<Content:View>:View {
    let initialOffset:CGFloat
    let save:(CGFloat)->Void
    var jump:DashboardScrollJump?=nil
    var observeOffset:((CGFloat)->Void)?=nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content:()->Content
    @PassiveState private var scroll=ScrollPosition()
    @PassiveState private var restoring=true
    @PassiveState private var current:CGFloat=0
    @PassiveState private var contentHeight:CGFloat=0
    private var palette:PassivePalette {PassivePalette(dark:scheme == .dark)}
    private func goTo(_ offset:CGFloat){
        restoring=false
        if reduceMotion {scroll.scrollTo(y:offset)}
        else {withAnimation(.easeOut(duration:0.15)){scroll.scrollTo(y:offset)}}
    }
    private var topButton:some View {
        Button{goTo(0)}label:{
            Image(systemName:"arrow.up").font(.system(size:17,weight:.semibold))
                .foregroundStyle(palette.green)
                .frame(width:42,height:42)
                .background(palette.card,in:Circle())
                .overlay(Circle().strokeBorder(palette.line))
                .shadow(color:.black.opacity(palette.dark ? 0.25:0.14),radius:5,y:2)
                .contentShape(Circle())
        }.buttonStyle(.plain)
            .help("Go to top")
            .accessibilityLabel("Go to top")
            .accessibilityIdentifier("DashboardGoToTop")
    }
    var body:some View {
        ScrollView {content()}
            .scrollPosition($scroll)
            .onScrollGeometryChange(for:CGFloat.self) { g in
                max(0,g.contentOffset.y+g.contentInsets.top)
            } action: { _,new in
                current=new
                observeOffset?(new)
                if !restoring {save(new)}
            }
            .onScrollGeometryChange(for:CGFloat.self) { $0.contentSize.height } action: { _,new in
                contentHeight=new
            }
            .onScrollPhaseChange { _,phase in
                // If someone scrolls immediately, their input takes priority.
                if phase == .interacting || phase == .tracking {restoring=false}
                if phase == .idle && !restoring {save(current)}
            }
            .onChange(of:jump){_,request in
                guard let request else{return}
                goTo(request.offset)
            }
            .task {
                guard initialOffset>0 else{restoring=false;return}
                // A fresh lazy stack has no geometry yet. Restore on its first
                // layout; retry once if the content grows during the first pass.
                for _ in 0..<8 {
                    if contentHeight>0 {break}
                    try? await Task.sleep(for:.milliseconds(25))
                    guard !Task.isCancelled,restoring else{return}
                }
                guard !Task.isCancelled,restoring else{return}
                scroll.scrollTo(y:initialOffset)
                try? await Task.sleep(for:.milliseconds(120))
                guard !Task.isCancelled,restoring else{return}
                if abs(current-initialOffset)>2 {scroll.scrollTo(y:initialOffset)}
                try? await Task.sleep(for:.milliseconds(80))
                guard !Task.isCancelled,restoring else{return}
                restoring=false
                // Preserve a requested offset until a real geometry appears.
                if contentHeight>0 {save(current)}
            }
            // Floating overlay, independent of content layout and the modal preview.
            .overlay(alignment:.bottomTrailing) {
                if DashboardContentScrollCurve.showTopButton(offset:current) {
                    topButton.padding(14)
                }
            }
    }
}


/// Native, local-only Chrome-style project rail. The permanently visible icon lane
/// reserves 48 points. Hover is an overlay; only explicit pin/unpin reflows content.
private struct DashboardRailItem:Equatable {
    let id:String
    let title:String
    let iconPath:String?
    let iconFile:Bool
    let custom:Data?
    var iconStamp:String? = nil
    var iconKey:String {
        if let custom{return id+"|custom|"+String(custom.hashValue)}
        return iconPath.map{$0+"|"+(iconStamp ?? "")} ?? id+"|"+title
    }
    static var help:Self {Self(id:DashboardTabSession.helpID,title:"Help",iconPath:nil,iconFile:false,custom:nil)}
    private init(id:String,title:String,iconPath:String?,iconFile:Bool,custom:Data?) {
        self.id=id;self.title=title;self.iconPath=iconPath;self.iconFile=iconFile;self.custom=custom
    }
    init(_ p:LocalProject,custom:Data?=nil) {
        id=p.id;title=p.name;self.custom=custom
        if custom != nil {iconPath=nil;iconFile=false;return}
        // Explicit project artwork, conventional website favicons, or an app
        // icon named after the project. Never fetch icons on the network.
        let compact=p.name.filter{$0.isLetter || $0.isNumber}
        let candidates=["project-icon.png","project-icon.svg","project-icon.icns","project-icon.jpg","ProjectIcon.png","ProjectIcon.icns","ProjectIcon.svg","favicon.ico","favicon.png","favicon.svg","public/favicon.ico","public/favicon.png","public/favicon.svg",compact+".icns","artwork/"+compact+".icns","Artwork/"+compact+".icns"]
        if let candidate=candidates.map({p.root.appendingPathComponent($0)}).first(where:{url in
            guard ProjectScanner.safe(url,under:p.root),
                  let v=try? url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
                  v.isRegularFile==true,let bytes=v.fileSize,bytes<=4*1024*1024 else{return false}
            return true
        }){
            iconPath=candidate.path;iconFile=true
            iconStamp=Self.stamp(candidate)
        } else {
            // Only use explicit artwork in a real local app, rather than
            // macOS's generic application document-grid placeholder.
            let bundleIcon=p.builds.lazy.compactMap{build -> URL? in
                guard build.url.pathExtension.lowercased()=="app",ProjectScanner.safe(build.url,under:p.root),
                      let bundle=Bundle(url:build.url),let name=bundle.object(forInfoDictionaryKey:"CFBundleIconFile") as? String,!name.isEmpty,
                      !name.lowercased().contains("unityplayer"),!name.contains("/"),!name.contains("\\"),
                      let url=bundle.url(forResource:(name as NSString).deletingPathExtension,withExtension:(name as NSString).pathExtension.isEmpty ? "icns":(name as NSString).pathExtension),
                      ProjectScanner.safe(url,under:p.root),let bytes=(try? url.resourceValues(forKeys:[.fileSizeKey]))?.fileSize,bytes<=4*1024*1024 else{return nil}
                return url
            }.first
            iconPath=bundleIcon?.path;iconFile=true
            iconStamp=bundleIcon.map(Self.stamp)
        }
    }
    private static func stamp(_ url:URL)->String {
        guard let values=try? url.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey]) else{return ""}
        return String(values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)+"|"+String(values.fileSize ?? 0)
    }
}
@MainActor private enum DashboardProjectIcons {
    static let cache=NSCache<NSString,NSImage>()
    static func image(_ item:DashboardRailItem)->NSImage {
        let key=item.iconKey as NSString
        if let cached=cache.object(forKey:key){return cached}
        let image: NSImage
        if item.id==DashboardTabSession.helpID {image=NSImage(systemSymbolName:"questionmark.circle",accessibilityDescription:"Help")!}
        else if let custom=item.custom,let decoded=NSImage(data:custom){image=decoded}
        else if let path=item.iconPath,let png=smallPNG(URL(fileURLWithPath:path)),let decoded=NSImage(data:png){image=decoded}
        else if DashboardProjectIconKind.kind(for:item.title) == .farm {image=farmBadge()}
        else{image=monogram(item.title)}
        cache.countLimit=150;cache.setObject(image,forKey:key)
        return image
    }
    static func smallPNG(_ url:URL)->Data? {
        let native: NSImage?
        // Decode a bounded thumbnail for raster formats; NSImage handles small vector/ICNS files.
        if let source=CGImageSourceCreateWithURL(url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
           let cg=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:128,kCGImageSourceCreateThumbnailWithTransform:true] as CFDictionary){
            native=NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height))
        } else {native=NSImage(contentsOf:url)}
        guard let native,native.size.width>0,native.size.height>0,
              let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:96,pixelsHigh:96,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),
              let ctx=NSGraphicsContext(bitmapImageRep:rep) else{return nil}
        NSGraphicsContext.saveGraphicsState();NSGraphicsContext.current=ctx;ctx.imageInterpolation = .high
        NSColor.clear.setFill();NSRect(x:0,y:0,width:96,height:96).fill(using:.copy)
        let scale=min(96/native.size.width,96/native.size.height)
        let w=native.size.width*scale,h=native.size.height*scale
        native.draw(in:NSRect(x:(96-w)/2,y:(96-h)/2,width:w,height:h),from:.zero,operation:.sourceOver,fraction:1)
        ctx.flushGraphics();NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using:.png,properties:[:])
    }
    /// Local code-native barn badge: recognizable at the smallest favicon size.
    /// Custom/explicit icon choices still take priority, so this is only a fallback.
    static func farmBadge()->NSImage {
        NSImage(size:NSSize(width:32,height:32),flipped:false){rect in
            let green=NSColor(calibratedRed:0.15,green:0.29,blue:0.21,alpha:1)
            let cream=NSColor(calibratedRed:0.94,green:0.82,blue:0.57,alpha:1)
            green.setFill()
            NSBezierPath(roundedRect:rect.insetBy(dx:1,dy:1),xRadius:7,yRadius:7).fill()
            // Simple vector silhouette, not a downloaded asset.
            cream.setFill()
            NSRect(x:7,y:7,width:18,height:14).fill()
            let roof=NSBezierPath()
            roof.move(to:NSPoint(x:5,y:20));roof.line(to:NSPoint(x:16,y:27))
            roof.line(to:NSPoint(x:27,y:20));roof.close();roof.fill()
            green.setFill();NSRect(x:13,y:7,width:6,height:10).fill()
            NSRect(x:8,y:20,width:16,height:1.1).fill()
            return true
        }
    }
    static func monogram(_ name:String)->NSImage {
        let hue=CGFloat(name.utf8.reduce(UInt32(2166136261)){($0 ^ UInt32($1)) &* 16777619} % 360)/360
        let parts=name.split(whereSeparator:{!$0.isLetter && !$0.isNumber})
        let initials=String(parts.prefix(2).compactMap(\.first)).uppercased()
        let text=(initials.isEmpty ? "?":initials) as NSString
        return NSImage(size:NSSize(width:32,height:32),flipped:false){rect in
            NSColor(calibratedHue:hue,saturation:0.53,brightness:0.65,alpha:1).setFill()
            NSBezierPath(roundedRect:rect.insetBy(dx:1,dy:1),xRadius:6,yRadius:6).fill()
            let attrs:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:15,weight:.bold),.foregroundColor:NSColor.white]
            let size=text.size(withAttributes:attrs)
            text.draw(at:NSPoint(x:rect.midX-size.width/2,y:rect.midY-size.height/2),withAttributes:attrs)
            return true
        }
    }
}
@MainActor private final class DashboardRailMotion:ObservableObject {
    static let compact:CGFloat=48
    static let expanded:CGFloat=204
    @Published private(set) var width:CGFloat=compact
    private(set) var hovered=false
    private(set) var pinned=false
    private var animation:CADisplayLink?
    private var from:CGFloat=compact,to:CGFloat=compact
    private var started:CFTimeInterval=0,duration:CFTimeInterval=0
    func hover(_ inside:Bool,source:NSView) {
        guard inside != hovered else{return}
        hovered=inside
        let target=hovered || pinned ? Self.expanded:Self.compact
        animate(target,source:source)
    }
    func pin(_ value:Bool) {
        guard pinned != value else{return}
        pinned=value
        // Pinning changes the main content inset, so it commits immediately.
        animation?.invalidate();animation=nil
        to=hovered || pinned ? Self.expanded:Self.compact
        width=to
    }
    func cancel() {animation?.invalidate();animation=nil}
    private func animate(_ target:CGFloat,source:NSView) {
        guard target != to else{return}
        animation?.invalidate();animation=nil
        from=width;to=target
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || abs(from-to)<0.5 {
            width=target;return
        }
        started=CACurrentMediaTime()
        duration=0.18*max(0.25,Double(abs(from-to)/(Self.expanded-Self.compact)))
        let link=source.displayLink(target:self,selector:#selector(tick(_:)))
        animation=link;link.add(to:.main,forMode:.common)
    }
    @objc private func tick(_ link:CADisplayLink) {
        let t=min(1,max(0,(CACurrentMediaTime()-started)/duration)),eased=t*t*(3-2*t)
        width=from+(to-from)*CGFloat(eased)
        if t>=1 {link.invalidate();animation=nil;width=to}
    }
}
private final class DashboardRailButton:NSButton {
    override func hitTest(_ point:NSPoint)->NSView? {super.hitTest(point)==nil ? nil:self}
}
private final class DashboardRailDocument:NSView {override var isFlipped:Bool{true}}
@MainActor private final class DashboardRailView:NSView {
    override var isOpaque:Bool{true}
    override func viewDidChangeEffectiveAppearance(){super.viewDidChangeEffectiveAppearance();updateBackground()}
    private func updateBackground(){
        // A floating rail covers the content, including AppKit focus rings.
        // Never sample or blend the window behind it; resolve a solid system colour.
        effectiveAppearance.performAsCurrentDrawingAppearance{
            layer?.backgroundColor=NSColor.windowBackgroundColor.withAlphaComponent(1).cgColor
        }
    }
    override var isFlipped:Bool{true}
    var motion:DashboardRailMotion?
    var onPin:((Bool)->Void)?
    var onSelect:((String?)->Void)?
    var onClose:((String)->Void)?
    var onStep:((Int)->Void)?
    var onReorder:((String,Int)->Void)?
    var interactive=true
    private var pointerTracking:NSTrackingArea?
    private var eventMonitor:Any?
    private var resignObserver:NSObjectProtocol?
    private let pin=NSButton()
    private let title=NSTextField(labelWithString:"OPEN TABS")
    private let home=DashboardRailButton()
    private let help=DashboardRailButton()
    private let line=NSBox()
    private let edge=NSBox()
    private let scroller=NSScrollView()
    private let tabDocument=DashboardRailDocument()
    private let insertionMarker=NSView()
    private struct RailDrag {
        let id:String
        let start:NSPoint
        var dragging=false
        var boundary:Int?
    }
    private var drag:RailDrag?
    private var rows=[(item:DashboardRailItem,view:NSView,button:DashboardRailButton,close:NSButton)]()
    private var savedItems=[DashboardRailItem]()
    private var selected:String?
    private var didConfigure=false
    private var middlePressed:String?
    private var wheel=DashboardWheelStepper()
    private var homeIcon:NSImage?
    private var labelByButton=[ObjectIdentifier:NSTextField]()
    private let compact:CGFloat=48,expanded:CGFloat=204
    override init(frame:NSRect){super.init(frame:frame);setup()}
    required init?(coder:NSCoder){fatalError("Unsupported rail coder")}
    private func setup(){
        wantsLayer=true;layer?.masksToBounds=true;clipsToBounds=true;updateBackground()
        setAccessibilityLabel("Open project tabs")
        pin.image=NSImage(systemSymbolName:"sidebar.leading",accessibilityDescription:"Pin tab bar")
        pin.isBordered=false;pin.target=self;pin.action=#selector(togglePin)
        pin.toolTip="Pin expanded tabs";pin.setAccessibilityLabel("Pin expanded tabs")
        addSubview(pin)
        title.font=NSFont.systemFont(ofSize:11,weight:.semibold);title.textColor = .secondaryLabelColor
        addSubview(title)
        home.bezelStyle = .rounded;home.setButtonType(.pushOnPushOff)
        home.target=self;home.action=#selector(selectHome);home.setAccessibilityLabel("Home");home.toolTip="Return to main dashboard"
        let homeImage=NSImage(systemSymbolName:"house.fill",accessibilityDescription:nil)!
        homeIcon=homeImage
        addSubview(home)
        addDecoration(home,label:"Home",image:homeImage)
        help.bezelStyle = .rounded
        help.target=self;help.action=#selector(openHelp);help.setAccessibilityLabel("Help");help.toolTip="Open Help tab"
        addSubview(help)
        addDecoration(help,label:"Help",image:NSImage(systemSymbolName:"questionmark.circle",accessibilityDescription:nil)!)
        line.boxType = .separator;edge.boxType = .separator;addSubview(line);addSubview(edge)
        scroller.documentView=tabDocument;scroller.drawsBackground=false;scroller.hasVerticalScroller=false;scroller.hasHorizontalScroller=false
        scroller.borderType = .noBorder;scroller.autohidesScrollers=true;addSubview(scroller)
        insertionMarker.wantsLayer=true;insertionMarker.isHidden=true
        insertionMarker.setAccessibilityElement(false)
        tabDocument.addSubview(insertionMarker)
    }
    func update(items:[DashboardRailItem],selected next:String?,pinned:Bool,enabled:Bool){
        interactive=enabled
        let oldSelection=selected
        selected=next
        if items != savedItems || !didConfigure {
            // A project disappearing or changing during the gesture invalidates its old boundary.
            cancelDrag()
            savedItems=items;didConfigure=true
            rows.forEach{$0.view.removeFromSuperview();labelByButton.removeValue(forKey:ObjectIdentifier($0.button))}
            rows=[]
            for item in items {
                let row=NSView()
                let button=DashboardRailButton()
                button.bezelStyle = .rounded;button.setButtonType(.pushOnPushOff)
                button.target=self;button.action=#selector(selectProject(_:));button.identifier=NSUserInterfaceItemIdentifier(item.id)
                button.toolTip=item.title;button.setAccessibilityLabel("Switch to "+item.title)
                let close=NSButton(image:NSImage(systemSymbolName:"xmark",accessibilityDescription:"Close "+item.title+" tab")!,target:self,action:#selector(closeProject(_:)))
                close.identifier=button.identifier;close.isBordered=false;close.toolTip="Close "+item.title+" tab";close.setAccessibilityLabel("Close "+item.title+" tab")
                row.addSubview(button);row.addSubview(close)
                let icon=DashboardProjectIcons.image(item)
                addDecoration(button,label:item.title,image:icon)
                tabDocument.addSubview(row,positioned:.below,relativeTo:insertionMarker);rows.append((item,row,button,close))
            }
        }
        pin.isEnabled=enabled;home.isEnabled=enabled;help.isEnabled=enabled
        home.state=next==nil ? .on:.off
        updateLabel(home,active:next==nil)
        for row in rows {
            let active=row.item.id==next
            row.button.isEnabled=enabled;row.close.isEnabled=enabled
            row.button.state=active ? .on:.off;updateLabel(row.button,active:active)
        }
        let hint=pinned ? "Unpin tab bar (expand on hover)":"Pin expanded tabs"
        pin.toolTip=hint;pin.setAccessibilityLabel(pinned ? "Unpin tab bar":"Pin expanded tabs")
        pin.contentTintColor=pinned ? .controlAccentColor:nil
        if !enabled {middlePressed=nil;cancelDrag();motion?.hover(false,source:self)}
        needsLayout=true
        if oldSelection != next {layoutSubtreeIfNeeded();revealSelected()}
    }
    private func updateLabel(_ b:DashboardRailButton,active:Bool){
        let label=labelByButton[ObjectIdentifier(b)]
        label?.font=NSFont.systemFont(ofSize:12,weight:active ? .semibold:.regular)
        label?.textColor=active ? .white:.labelColor
    }
    private func addDecoration(_ b:DashboardRailButton,label:String,image:NSImage){
        b.clipsToBounds=true;b.title="";b.image=nil;b.imagePosition = .noImage
        let icon=NSImageView(image:image);icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints=false;b.addSubview(icon)
        let labelView=NSTextField(labelWithString:label);labelView.font=NSFont.systemFont(ofSize:12);labelView.lineBreakMode = .byTruncatingTail
        labelView.translatesAutoresizingMaskIntoConstraints=false;b.addSubview(labelView)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo:b.leadingAnchor,constant:8),icon.widthAnchor.constraint(equalToConstant:20),icon.heightAnchor.constraint(equalToConstant:20),icon.centerYAnchor.constraint(equalTo:b.centerYAnchor),
            labelView.leadingAnchor.constraint(equalTo:b.leadingAnchor,constant:45),labelView.widthAnchor.constraint(equalToConstant:112),labelView.centerYAnchor.constraint(equalTo:b.centerYAnchor)
        ])
        labelByButton[ObjectIdentifier(b)]=labelView
    }
    override func layout(){
        super.layout()
        let w=max(compact,min(expanded,bounds.width)),h=bounds.height
        let reveal=max(0,min(1,(w-compact)/(expanded-compact)))
        pin.frame=NSRect(x:8,y:10,width:32,height:30)
        title.frame=NSRect(x:48,y:16,width:140,height:19);title.isHidden=reveal<0.001
        home.frame=NSRect(x:6,y:45,width:w-12,height:34)
        line.frame=NSRect(x:12,y:86,width:max(1,w-24),height:1)
        // The fixed help affordance never participates in tab drag/reorder.
        scroller.frame=NSRect(x:6,y:96,width:w-12,height:max(0,h-146))
        help.frame=NSRect(x:6,y:max(96,h-42),width:w-12,height:34)
        tabDocument.frame=NSRect(x:0,y:0,width:max(1,w-12),height:max(0,CGFloat(rows.count)*39-5))
        for (i,row) in rows.enumerated(){
            row.view.frame=NSRect(x:0,y:CGFloat(i)*39,width:w-12,height:34)
            row.button.frame=NSRect(x:0,y:0,width:w-12-26*reveal,height:34)
            // Close follows the animated outer edge. It cannot intercept an icon.
            row.close.frame=NSRect(x:w-12-24,y:2,width:24,height:30)
            row.close.alphaValue=reveal;row.close.isHidden=reveal<0.60
        }
        updateInsertionMarker()
        edge.frame=NSRect(x:w-1,y:0,width:1,height:h)
    }
    private func revealSelected(){
        if let row=rows.first(where:{$0.item.id==selected}){tabDocument.scrollToVisible(row.view.frame)}
    }
    @objc private func togglePin(){guard interactive else{return};onPin?(!(motion?.pinned ?? false))}
    @objc private func selectHome(){guard interactive else{return};onSelect?(nil)}
    @objc private func openHelp(){guard interactive else{return};onSelect?(DashboardTabSession.helpID)}
    @objc private func selectProject(_ b:NSButton){if interactive,let id=b.identifier?.rawValue{onSelect?(id)}}
    @objc private func closeProject(_ b:NSButton){if interactive,let id=b.identifier?.rawValue{onClose?(id)}}
    override func updateTrackingAreas(){
        if let pointerTracking{removeTrackingArea(pointerTracking)}
        super.updateTrackingAreas()
        let a=NSTrackingArea(rect:.zero,options:[.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil)
        addTrackingArea(a);pointerTracking=a
    }
    override func mouseEntered(with event:NSEvent){checkHover()}
    override func mouseExited(with event:NSEvent){checkHover()}
    private func checkHover(){
        guard let window,window.isKeyWindow else{return}
        motion?.hover(interactive && (drag != nil || contains(window.mouseLocationOutsideOfEventStream)),source:self)
    }
    private func contains(_ p:NSPoint)->Bool {bounds.contains(convert(p,from:nil))}
    override func viewDidMoveToWindow(){
        super.viewDidMoveToWindow()
        detachEvents()
        guard let window else{return}
        window.acceptsMouseMovedEvents=true
        eventMonitor=NSEvent.addLocalMonitorForEvents(matching:[.mouseMoved,.scrollWheel,.otherMouseDown,.otherMouseUp,.leftMouseDown,.leftMouseDragged,.leftMouseUp,.keyDown]){[weak self] e in
            guard let self,e.window===self.window,self.interactive else{return e}
            let inside=self.contains(e.locationInWindow)
            switch e.type {
            case .keyDown:
                if e.keyCode==53,self.drag != nil {self.cancelDrag();self.checkHover();return nil}
                let flags=e.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if e.keyCode==48 && (flags == .control || flags==[.control,.shift]) {
                    let choices:[String?]=[nil]+self.savedItems.map{Optional($0.id)}
                    let index=choices.firstIndex(where:{$0==self.selected}) ?? 0
                    let next=(index+(flags.contains(.shift) ? choices.count-1:1)) % choices.count
                    self.onSelect?(choices[next]);return nil
                }
                if flags == .command,e.charactersIgnoringModifiers=="1" {self.onSelect?(nil);return nil}
                if flags == .command,e.charactersIgnoringModifiers=="w",let id=self.selected {self.onClose?(id);return nil}
                return e
            case .mouseMoved:
                self.motion?.hover(inside || self.drag != nil,source:self);return e
            case .leftMouseDown:
                guard inside,e.modifierFlags.intersection([.control,.command,.option,.shift]).isEmpty,
                      let id=self.dragTarget(at:e.locationInWindow) else{return e}
                self.drag=RailDrag(id:id,start:e.locationInWindow)
                self.motion?.hover(true,source:self)
                return nil
            case .leftMouseDragged:
                guard var gesture=self.drag else{return e}
                if hypot(e.locationInWindow.x-gesture.start.x,e.locationInWindow.y-gesture.start.y)>=5 {gesture.dragging=true}
                if gesture.dragging {
                    self.autoScrollDrag(at:e.locationInWindow)
                    gesture.boundary=self.insertionBoundary(at:e.locationInWindow)
                }
                self.drag=gesture;self.updateInsertionMarker();return nil
            case .leftMouseUp:
                guard let gesture=self.drag else{return e}
                let boundary=gesture.dragging ? self.insertionBoundary(at:e.locationInWindow):nil
                self.cancelDrag();self.checkHover()
                if let boundary {self.onReorder?(gesture.id,boundary)}
                else if !gesture.dragging,self.dragTarget(at:e.locationInWindow)==gesture.id {self.onSelect?(gesture.id)}
                return nil
            case .scrollWheel:
                if self.drag != nil {return inside ? nil:e}
                self.motion?.hover(inside,source:self)
                guard inside else{return e}
                if abs(e.scrollingDeltaY)>=abs(e.scrollingDeltaX),
                   let step=self.wheel.step(delta:e.scrollingDeltaY,precise:e.hasPreciseScrollingDeltas,momentum:!e.momentumPhase.isEmpty,begin:e.phase.contains(.began),end:e.phase.contains(.ended)||e.phase.contains(.cancelled),time:e.timestamp){self.onStep?(step)}
                return nil
            case .otherMouseDown,.otherMouseUp:
                guard e.buttonNumber==2 else{return e}
                let key=inside ? self.middleTarget(at:e.locationInWindow):nil
                if e.type == .otherMouseDown {self.middlePressed=key;return key==nil ? e:nil}
                guard let down=self.middlePressed else{return e}
                self.middlePressed=nil
                if down==key{self.onClose?(down)}
                return nil
            default: return e
            }
        }
        resignObserver=NotificationCenter.default.addObserver(forName:NSWindow.didResignKeyNotification,object:window,queue:.main){[weak self] _ in
            Task{@MainActor in
                guard let self else{return}
                self.middlePressed=nil;self.cancelDrag();self.motion?.hover(false,source:self)
            }
        }
    }
    private func dragTarget(at p:NSPoint)->String? {
        guard contains(p),scroller.contentView.bounds.contains(scroller.contentView.convert(p,from:nil)) else{return nil}
        return rows.first(where:{$0.button.bounds.contains($0.button.convert(p,from:nil))})?.item.id
    }
    private func insertionBoundary(at p:NSPoint)->Int? {
        guard contains(p),scroller.contentView.bounds.contains(scroller.contentView.convert(p,from:nil)) else{return nil}
        let y=tabDocument.convert(p,from:nil).y
        let position=Int(floor((y+22)/39))
        return max(0,min(rows.count,position))
    }
    private func autoScrollDrag(at p:NSPoint){
        let clip=scroller.contentView,point=clip.convert(p,from:nil),visible=clip.bounds
        guard visible.contains(point),tabDocument.bounds.height>visible.height else{return}
        let delta:CGFloat=point.y<visible.minY+22 ? -18:(point.y>visible.maxY-22 ? 18:0)
        guard delta != 0 else{return}
        clip.scroll(to:NSPoint(x:visible.minX,y:max(0,min(tabDocument.bounds.height-visible.height,visible.minY+delta))))
        scroller.reflectScrolledClipView(clip)
    }
    private func updateInsertionMarker(){
        guard let gesture=drag,gesture.dragging,let boundary=gesture.boundary,
              let source=rows.firstIndex(where:{$0.item.id==gesture.id}),
              boundary != source,boundary != source+1 else{insertionMarker.isHidden=true;return}
        let h=tabDocument.bounds.height
        insertionMarker.frame=NSRect(x:2,y:max(0,min(h-3,CGFloat(boundary)*39-4)),width:max(1,tabDocument.bounds.width-4),height:3)
        effectiveAppearance.performAsCurrentDrawingAppearance{insertionMarker.layer?.backgroundColor=NSColor.controlAccentColor.cgColor}
        insertionMarker.isHidden=false
    }
    private func cancelDrag(){drag=nil;insertionMarker.isHidden=true}
    private func middleTarget(at p:NSPoint)->String? {
        guard contains(p),scroller.contentView.bounds.contains(scroller.contentView.convert(p,from:nil)) else{return nil}
        return rows.first(where:{$0.view.bounds.contains($0.view.convert(p,from:nil))})?.item.id
    }
    func detachEvents(){
        if let eventMonitor{NSEvent.removeMonitor(eventMonitor)}
        eventMonitor=nil
        if let resignObserver{NotificationCenter.default.removeObserver(resignObserver)}
        resignObserver=nil;middlePressed=nil;cancelDrag()
    }
}
private struct DashboardNativeRail:NSViewRepresentable {
    let items:[DashboardRailItem]
    let selected:String?
    let pinned:Bool
    let enabled:Bool
    let motion:DashboardRailMotion
    let onPin:(Bool)->Void
    let onSelect:(String?)->Void
    let onClose:(String)->Void
    let onStep:(Int)->Void
    let onReorder:(String,Int)->Void
    func makeNSView(context:Context)->DashboardRailView {DashboardRailView(frame:.zero)}
    func updateNSView(_ v:DashboardRailView,context:Context){
        v.motion=motion
        v.onPin={value in motion.pin(value);onPin(value)}
        v.onSelect=onSelect;v.onClose=onClose;v.onStep=onStep;v.onReorder=onReorder
        v.update(items:items,selected:selected,pinned:pinned,enabled:enabled)
    }
    static func dismantleNSView(_ v:DashboardRailView,coordinator:()){
        v.detachEvents();v.motion?.cancel()
    }
}
private struct DashboardRailOverlay:View {
    let items:[DashboardRailItem]
    let selected:String?
    @Binding var pinned:Bool
    let enabled:Bool
    let onSelect:(String?)->Void
    let onClose:(String)->Void
    let onStep:(Int)->Void
    let onReorder:(String,Int)->Void
    @StateObject private var motion=DashboardRailMotion()
    var body:some View {
        DashboardNativeRail(items:items,selected:selected,pinned:pinned,enabled:enabled,motion:motion,onPin:{pinned=$0},onSelect:onSelect,onClose:onClose,onStep:onStep,onReorder:onReorder)
            .frame(width:motion.width).frame(maxHeight:.infinity)
            .allowsHitTesting(enabled)
            .onChange(of:pinned,initial:true){_,value in motion.pin(value)}
    }
}

/// Smooth only discrete vertical wheel events inside a native content scroller.
    /// No synthetic events, system settings, background work, or trackpad interception.
@MainActor private final class DashboardSmoothScrollView:NSView {
    private var monitor:Any?
    private weak var scroll:NSScrollView?
    private var animation:CADisplayLink?
    private var from:CGFloat=0,target:CGFloat=0
    private var started:CFTimeInterval=0
    var enabled=true {didSet {if !enabled {stop()}}}
    override func hitTest(_ point:NSPoint)->NSView?{nil}
    override func viewDidMoveToWindow(){
        super.viewDidMoveToWindow();detach()
        guard window != nil else{return}
        monitor=NSEvent.addLocalMonitorForEvents(matching:[.scrollWheel,.leftMouseDown,.rightMouseDown,.keyDown]){[weak self] event in
            guard let self,event.window===self.window else{return event}
            guard self.enabled else{return event}
            guard event.type == .scrollWheel else{self.stop();return event}
            if event.hasPreciseScrollingDeltas || !event.momentumPhase.isEmpty {self.stop();return event}
            guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                  event.modifierFlags.intersection([.command,.control,.option,.shift]).isEmpty,
                  abs(event.scrollingDeltaY)>abs(event.scrollingDeltaX),event.scrollingDeltaY != 0,
                  let scroller=self.contentScroller(at:event.locationInWindow) else{return event}
            return self.move(scroller,event.scrollingDeltaY) ? nil:event
        }
    }
    private func contentScroller(at point:NSPoint)->NSScrollView? {
        guard let root=window?.contentView else{return nil}
        // Overlay rail has its own wheel navigation. It must never be mistaken
        // for a content scroll view even if the website/content lies behind it.
        func railContains(_ view:NSView)->Bool {
            if view.isHidden{return false}
            if let rail=view as? DashboardRailView,rail.bounds.contains(rail.convert(point,from:nil)){return true}
            return view.subviews.contains(where:railContains)
        }
        if railContains(root){return nil}
        var hit=root.hitTest(root.convert(point,from:nil))
        while let view=hit{
            if let s=view as? NSScrollView,let doc=s.documentView,
               s.contentView.bounds.contains(s.contentView.convert(point,from:nil)),
               doc.frame.height>s.contentView.bounds.height+1{return s}
            hit=view.superview
        }
        return nil
    }
    private func move(_ scroller:NSScrollView,_ delta:CGFloat)->Bool{
        let clip=scroller.contentView
        let current=clip.bounds.origin.y
        let continuing=scroll===scroller && animation != nil
        let base=continuing ? target:current
        let amount=DashboardContentScrollCurve.distance(delta:delta,line:scroller.verticalLineScroll,viewport:clip.bounds.height)
        let direction:CGFloat=clip.isFlipped ? -1:1
        var desired=clip.bounds;desired.origin.y=base+direction*amount
        let next=clip.constrainBoundsRect(desired).origin.y
        if abs(next-current)<0.5 {stop();return false}
        animation?.invalidate();scroll=scroller;from=current;target=next;started=CACurrentMediaTime()
        let link=scroller.displayLink(target:self,selector:#selector(tick(_:)))
        animation=link;link.add(to:.main,forMode:.common)
        return true
    }
    @objc private func tick(_ link:CADisplayLink){
        guard let scroller=scroll,scroller.window===window else{stop();return}
        let clip=scroller.contentView
        let progress=min(1,(CACurrentMediaTime()-started)/DashboardContentScrollCurve.duration)
        var next=clip.bounds;next.origin.y=DashboardContentScrollCurve.position(from:from,to:target,progress:progress)
        let point=clip.constrainBoundsRect(next).origin
        clip.scroll(to:point);scroller.reflectScrolledClipView(clip)
        if progress>=1{stop()}
    }
    private func stop(){animation?.invalidate();animation=nil;scroll=nil}
    func detach(){stop();if let monitor{NSEvent.removeMonitor(monitor)};monitor=nil}
}
private struct DashboardSmoothScrollHost:NSViewRepresentable {
    let enabled:Bool
    func makeNSView(context:Context)->DashboardSmoothScrollView{
        let view=DashboardSmoothScrollView();view.enabled=enabled;return view
    }
    func updateNSView(_ nsView:DashboardSmoothScrollView,context:Context){nsView.enabled=enabled}
    static func dismantleNSView(_ nsView:DashboardSmoothScrollView,coordinator:()){nsView.detach()}
}
// Let the normal key-view loop work, but start a newly opened window with no
// control selected. Clear AppKit's automatic initial first responder exactly once;
// never repeat on refresh, tab switches, or subsequent window activations.
private final class DashboardInitialFocusView:NSView {
    private var cleared=false
    private var observing=false
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard !cleared,let window else{return}
        if window.isKeyWindow {clearInitialFocus()}
        else if !observing {
            observing=true
            NotificationCenter.default.addObserver(self,selector:#selector(windowBecameKey(_:)),
                                                  name:NSWindow.didBecomeKeyNotification,object:window)
        }
    }
    @objc private func windowBecameKey(_ notification:Notification){clearInitialFocus()}
    private func clearInitialFocus(){
        guard !cleared else{return}
        cleared=true
        NotificationCenter.default.removeObserver(self,name:NSWindow.didBecomeKeyNotification,object:nil)
        DispatchQueue.main.async { [weak self] in
            guard let window=self?.window,window.isKeyWindow else{return}
            window.initialFirstResponder=nil
            window.makeFirstResponder(nil)
        }
    }
    deinit{NotificationCenter.default.removeObserver(self)}
}
private struct DashboardInitialFocusHost:NSViewRepresentable {
    func makeNSView(context:Context)->DashboardInitialFocusView{DashboardInitialFocusView()}
    func updateNSView(_ nsView:DashboardInitialFocusView,context:Context){}
}
// Observe only clicks inside this window while the search field is focused.
// Forward the original click unchanged so buttons, tabs and previews still work.
private final class DashboardSearchDismissView:NSView {
    var enabled=false {didSet {updateMonitor()}}
    var dismiss:(()->Void)?
    private var monitor:Any?
    override func viewDidMoveToWindow(){super.viewDidMoveToWindow();updateMonitor()}
    private func updateMonitor(){
        if !enabled || window==nil {
            detach()
        } else if monitor==nil {
            monitor=NSEvent.addLocalMonitorForEvents(matching:.leftMouseDown){[weak self] event in
                guard let self,self.enabled,let window=self.window,event.window===window,
                      !self.bounds.contains(self.convert(event.locationInWindow,from:nil)) else{return event}
                self.dismiss?()
                window.makeFirstResponder(nil)
                return event
            }
        }
    }
    func detach(){if let monitor{NSEvent.removeMonitor(monitor)};monitor=nil}
    deinit{if let monitor{NSEvent.removeMonitor(monitor)}}
}
private struct DashboardSearchDismissHost:NSViewRepresentable {
    let enabled:Bool
    let dismiss:()->Void
    func makeNSView(context:Context)->DashboardSearchDismissView{
        let view=DashboardSearchDismissView();view.dismiss=dismiss;view.enabled=enabled;return view
    }
    func updateNSView(_ nsView:DashboardSearchDismissView,context:Context){nsView.dismiss=dismiss;nsView.enabled=enabled}
    static func dismantleNSView(_ nsView:DashboardSearchDismissView,coordinator:()){nsView.detach()}
}
/// Help is an ordinary closeable tab, with no network, project scans, or previews.
private struct DashboardHelpPage:View {
    let palette:PassivePalette
    let initialOffset:CGFloat
    let save:(CGFloat)->Void
    @PassiveState private var active:Chapter = .overview
    @PassiveState private var currentOffset:CGFloat=0
    @PassiveState private var chapterFrames:[Chapter:CGRect]=[:]
    @PassiveState private var jump:DashboardScrollJump?
    private enum Chapter:String,CaseIterable {
        case overview="Overview"
        case tabs="Tabs & navigation"
        case discovery="Project discovery & overview"
        case home="Home sections"
        case search="Search & documents"
        case builds="Builds, media & previews"
        case appearance="Appearance & privacy"
        var symbol:String {
            switch self {
            case .overview:return "questionmark.circle"
            case .tabs:return "sidebar.leading"
            case .discovery:return "folder.badge.gearshape"
            case .home:return "house"
            case .search:return "magnifyingglass"
            case .builds:return "photo.on.rectangle"
            case .appearance:return "lock.shield"
            }
        }
    }
    private struct ChapterFrames:PreferenceKey {
        static let defaultValue:[Chapter:CGRect]=[:]
        static func reduce(value:inout [Chapter:CGRect],nextValue:()->[Chapter:CGRect]) {
            value.merge(nextValue(),uniquingKeysWith:{_,new in new})
        }
    }
    private func marker(_ chapter:Chapter)->some View {
        GeometryReader { geometry in
            Color.clear.preference(key:ChapterFrames.self,value:[chapter:geometry.frame(in:.named("DashboardHelpReader"))])
        }
    }
    private func section(_ chapter:Chapter,@ViewBuilder body:()->some View)->some View {
        VStack(alignment:.leading,spacing:10){
            Label(chapter.rawValue,systemImage:chapter.symbol).font(DashboardType.heading).foregroundStyle(palette.green)
                .accessibilityAddTraits(.isHeader)
            body()
        }.frame(maxWidth:.infinity,alignment:.leading).passiveCard(palette)
            .background(marker(chapter)).id(chapter)
    }
    private func chapterRow(_ chapter:Chapter,action:@escaping ()->Void)->some View {
        Button(action:action) {
            HStack(spacing:8) {
                Text(String(format:"%02d",(Chapter.allCases.firstIndex(of:chapter) ?? 0)+1))
                    .font(DashboardType.small.weight(.semibold)).monospacedDigit().frame(width:21,alignment:.leading)
                Text(chapter.rawValue).lineLimit(2).fixedSize(horizontal:false,vertical:true)
                Spacer(minLength:0)
            }.font(DashboardType.caption.weight(active==chapter ? .semibold:.medium))
                .foregroundStyle(active==chapter ? palette.green:palette.muted)
                .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,9).padding(.vertical,9)
                .background(active==chapter ? palette.green.opacity(0.13):Color.clear,in:RoundedRectangle(cornerRadius:8))
                .overlay(alignment:.leading) {
                    if active==chapter {Capsule().fill(palette.green).frame(width:3).padding(.vertical,4)}
                }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(chapter.rawValue)
            .accessibilityAddTraits(active==chapter ? [.isSelected]:[])
            .help("Jump to "+chapter.rawValue)
    }
    private func currentChapter(_ frames:[Chapter:CGRect],height:CGFloat)->Chapter {
        // Pick the last heading crossing the reader's upper edge. The last
        // chapter is selected at the bottom even when its header cannot align.
        if let end=frames[.appearance],end.maxY<=height-12,end.minY<height*0.65 {return .appearance}
        return Chapter.allCases.last(where:{(frames[$0]?.minY ?? .infinity)<=36}) ?? .overview
    }
    private func item(_ title:String,_ explanation:String)->some View {
        VStack(alignment:.leading,spacing:3){
            Text(title).font(DashboardType.subheading)
            Text(explanation).font(DashboardType.body).foregroundStyle(palette.muted).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var body:some View {
        GeometryReader { geometry in
            HStack(spacing:0) {
                    ScrollView {
                        VStack(alignment:.leading,spacing:4) {
                            Text("HELP CHAPTERS").font(DashboardType.small.weight(.semibold)).foregroundStyle(palette.muted)
                                .padding(.horizontal,9).padding(.bottom,7)
                            ForEach(Chapter.allCases,id:\.self){ chapter in
                                chapterRow(chapter) {
                                    guard chapter == .overview || chapterFrames[chapter] != nil else{return}
                                    let destination=chapter == .overview ? 0:max(0,currentOffset+(chapterFrames[chapter]?.minY ?? 0))
                                    jump=DashboardScrollJump(offset:destination)
                                    active=chapter
                                }
                            }
                        }.padding(11).frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(width:geometry.size.width>=700 ? 202:146)
                        .background(palette.card.opacity(0.66))
                    Divider()
                    RememberedProjectScroll(initialOffset:initialOffset,save:save,jump:jump,observeOffset:{currentOffset=$0}) {
                        VStack(spacing:0) {
                            Color.clear.frame(height:0).id(Chapter.overview).background(marker(.overview))
                            content.padding(20).frame(maxWidth:1000).frame(maxWidth:.infinity)
                        }
                    }.coordinateSpace(name:"DashboardHelpReader")
                        .onPreferenceChange(ChapterFrames.self){frames in
                            chapterFrames=frames
                            active=currentChapter(frames,height:geometry.size.height)
                        }
            }
        }.accessibilityElement(children:.contain).accessibilityIdentifier("DashboardHelpPage")
    }
    private var content:some View {
        VStack(alignment:.leading,spacing:15){
            Label("Studio Dashboard Help",systemImage:"questionmark.circle.fill").font(DashboardType.title).accessibilityAddTraits(.isHeader)
            Text("A local, read-only workspace for checking what changed, opening project files and testing builds.").foregroundStyle(palette.muted)
            section(.tabs){
                item("Home and project tabs","Home is permanent. Click a project card to open its own tab. Hover over the icon rail to expand it, or use the top pin button to keep it expanded. Click or scroll the wheel over the rail to switch tabs; drag tabs up or down to reorder. Middle-click or use × to close a tab. The Help button opens this same tab without creating duplicates.")
                item("Pick up where you left off","Open tabs, their order, selected tab and scroll positions are restored when you reopen the app. New or previously closed tabs start at the top. Missing projects are skipped, and inactive tabs load only when selected.")
                item("Keyboard shortcuts","Control–Tab / Control–Shift–Tab cycle tabs. Command–1 returns to Home. Command–W closes the selected tab (or the window on Home). Ordinary scrolling stays in the page; trackpad gestures remain native.")
                item("Settings","Open Studio Dashboard → Settings (Command–comma). General controls session restoration and smooth physical wheel scrolling. Appearance controls Auto/Light/Dark and whether the tab rail auto-expands on hover or stays pinned. Projects manages read-only discovery sources and additional project folders or collections. Changes take effect immediately except session restoration, which applies at next launch.")
                item("Go to top","After scrolling down a long page, the circular up-arrow appears at the bottom right. Click it to return quickly to the very top; it disappears when you are near the start.")
            }
            section(.discovery){
                item("Project folders","The Projects page discovers folders in ~/Projects and registered local Codex project roots. Settings → Projects lets you toggle Codex discovery, add a project directory or a collection of projects, and remove custom sources. Missing and duplicate roots are skipped.")
                item("Project cards","Favourites appear first, followed by the latest meaningful file updates. Click anywhere on a card to open it; the star pins it and the change count opens its changes. Right-click a card or project icon to choose or reset a local image. Git labels describe the current repository state, not agent activity.")
                item("Local refresh","Project files are monitored while the window is open; discovery checks for membership changes periodically. The footer shows the latest refresh time. No manual refresh is usually needed.")
            }
            section(.home){
                item("Projects","See your local projects and current status. Open a project to read its status, documents, builds and previews.")
                item("Recent activity","Browse saved document, build and media changes in timestamp order. Filter by type and switch between compact List and thumbnail Gallery. Scroll to load more.")
                item("Favourites","Star a project or document to pin it here. Click the star again to remove it; the original file is unchanged.")
                item("Review","An amber badge counts all builds not yet marked tested or changed since the last test. Filter the queue by project and inspect recent clips. Mark tested only after personally testing that exact build; Clear tested mark removes your mark.")
            }
            section(.search){
                item("Search from Home","Click Search to find projects, filenames and recognised document text. Clicking outside Search dismisses focus without clearing your query. Include history searches archived text as well. A document opened from search highlights its matching text.")
                item("Project documents","Click the status, goals, brief, history or other recognised document to read it without changing files. Use the star to pin and Reveal to find the actual file. The document Find field (Command–F) provides a match count and previous/next navigation.")
                item("Git changes","Show changes offers separate review and Git comparisons. Git: Working vs HEAD includes staged and unstaged edits; it never stages or modifies a file. Git: Latest commit compares the last commit affecting that path with its first parent. A renamed path appears as an addition. Show document returns to reading; Refresh re-reads the diff.")
                item("Changes since last review","A project's change badge lists new and updated recognised files since your last acknowledgement. Opening an updated document here compares the current text with its last saved review, even without Git. Mark as seen acknowledges just one file, from its preview or change row, and refreshes only its eligible text baseline. Mark all as seen clears the whole project’s indicator. Neither action marks a build tested. HISTORY edits, binary files and oversized text are excluded. Older reviews without a saved snapshot cannot be reconstructed.")
            }
            section(.builds){
                item("Builds and deliverables","Inspect discovered apps and packages, version/build numbers, modification date and logical size. Open launches the default app; Reveal selects it in Finder. Rebuilt packages may need retesting. The test mark tracks local metadata, not full content integrity.")
                item("Preview controls","Click an image, clip or document to open a preview without leaving the current page. Use Left/Right Arrow or the onscreen chevrons to browse. The media sequence stays stable while the preview is open. Video and audio use native playback controls and start paused. Other supported formats use Quick Look.")
                item("Maximise, restore and close","The centred Maximise / Restore button fills the app window or returns to the default preview size. Click Done, Esc or the applicable backdrop/image to close. Open project jumps from a preview to its project; Open and Reveal use the default app and Finder.")
            }
            section(.appearance){
                item("Appearance","Use the top-right menu or Settings for Auto (system), Dark or Light. The centred date/time follows your Mac. Tooltips and accessibility labels explain controls.")
                item("Local data only","The app never calls an AI model, sends agent reports, reads conversations or writes project files. It reads project files and local metadata; favourites, test marks, review metadata, custom icons, discovery settings and tab state are saved in macOS app preferences. Small reviewed text snapshots are private local Application Support files (512 KiB per document, 32 MiB / 512 entries total). Clear them in Settings → General without changing project files or review marks. Search and image caches are bounded and recreated as needed.")
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

/// Coalesce wheel-driven geometry changes; navigation and orderly exit flush the
/// most recent small snapshot immediately. No scroll action mounts another page.
@MainActor private final class DashboardSessionWriter {
    private var pending:DashboardTabSession?
    private var saved:DashboardTabSession?
    private var task:Task<Void,Never>?
    let enabled:Bool
    init(enabled:Bool){self.enabled=enabled}
    func record(_ session:DashboardTabSession,immediate:Bool=false) {
        guard enabled else{return}
        pending=session
        if immediate {flush();return}
        guard task==nil else{return}
        task=Task {[weak self] in
            try? await Task.sleep(for:.milliseconds(220))
            guard !Task.isCancelled else{return}
            self?.flush()
        }
    }
    func flush(){
        task?.cancel();task=nil
        guard let next=pending,next != saved else{return}
        next.save();saved=next
    }
}

struct PassiveHome: View {
    @ObservedObject var store:PassiveStore
    @Environment(\.colorScheme) private var scheme
    let autoRefresh:Bool
    @PassiveState private var projectTabs:ProjectTabState
    private var railPinned:Bool {store.railPinned}
    @PassiveState private var sessionWriter:DashboardSessionWriter
    private var selected:String? {projectTabs.selected}
    private var showingHelp:Bool {selected==DashboardTabSession.helpID}
    init(store:PassiveStore, initialProject:String?=nil, autoRefresh:Bool=true, persistSession:Bool?=nil) {
        self.store=store;self.autoRefresh=autoRefresh
        let persist=persistSession ?? (autoRefresh && initialProject==nil)
        let session=persist ? DashboardTabSession.launch(restoring:store.restoresSession):DashboardTabSession()
        self._projectTabs=PassiveState(wrappedValue:persist ? ProjectTabState(restoring:session):ProjectTabState(initial:initialProject))
        self._sessionWriter=PassiveState(wrappedValue:DashboardSessionWriter(enabled:persist))
        self._tab=PassiveState(wrappedValue:HomeTab(rawValue:session.homeSection) ?? .projects)
        self._projectMediaModes=PassiveState(wrappedValue:session.mediaModes.compactMapValues{FileDisplayMode(rawValue:$0)})
    }
    private enum HomeTab:String,CaseIterable {case projects="Projects",recent="Recent activity",favourites="Favourites",review="Review"}
    @PassiveState private var tab:HomeTab = .projects
    @PassiveState private var recentFilter="All"
    private enum FileDisplayMode:String,CaseIterable {case list="List",gallery="Gallery"}
    @PassiveState private var recentMode:FileDisplayMode = .list
    @PassiveState private var projectMediaModes:[String:FileDisplayMode] = [:]
    @PassiveState private var reviewProjectID:String?
    private var changesExpanded:Bool {
        get {selected.map{projectTabs.expanded.contains($0)} ?? false}
        nonmutating set {if let selected {projectTabs.setChanges(newValue,for:selected);recordSession(immediate:true)}}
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
    private func recordSession(immediate:Bool=false) {
        sessionWriter.record(projectTabs.snapshot(homeSection:tab.rawValue,railPinned:railPinned,
                                                  mediaModes:projectMediaModes.mapValues(\.rawValue)),immediate:immediate)
    }
    private func saveTabOffset(_ offset:CGFloat,id:String) {
        projectTabs.setOffset(offset,for:id);recordSession()
    }
    private func saveHomeOffset(_ offset:CGFloat,section:String) {
        projectTabs.setHomeOffset(offset,for:section);recordSession()
    }
    private func reconcileTabs(_ projects:[LocalProject]) {
        let available=Set(projects.map(\.id))
        if let selected,selected != DashboardTabSession.helpID,!available.contains(selected){closePreview()}
        projectTabs.reconcile(available)
        projectMediaModes=projectMediaModes.filter{available.contains($0.key)}
        if let previewProjectID,!available.contains(previewProjectID){closePreview()}
        recordSession(immediate:true)
    }
    private func goToProject(_ project:LocalProject,showChanges:Bool=false){
        closePreview()
        projectTabs.open(project.id,showChanges:showChanges)
        recordSession(immediate:true)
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
                if showingHelp {
                    DashboardHelpPage(palette:palette,initialOffset:projectTabs.offsets[DashboardTabSession.helpID] ?? 0,
                                      save:{saveTabOffset($0,id:DashboardTabSession.helpID)})
                        .id(DashboardTabSession.helpID)
                } else if let project {
                    RememberedProjectScroll(initialOffset:projectTabs.offsets[project.id] ?? 0,save:{saveTabOffset($0,id:project.id)}) {
                        detail(project).padding(20).frame(maxWidth:1100).frame(maxWidth:.infinity)
                    }.id(project.id)
                } else if selected != nil || (store.lastRefresh==nil && autoRefresh && !searching) {
                    VStack(spacing:12){ProgressView();Text("Discovering local projects…").foregroundStyle(palette.muted)}
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                } else {
                    let section=tab.rawValue
                    RememberedProjectScroll(initialOffset:searching ? 0:(projectTabs.homeOffsets[section] ?? 0),save:{offset in
                        if !searching {saveHomeOffset(offset,section:section)}
                    }) {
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
                                Text("Local projects").font(DashboardType.section)
                                Text("Read-only · directly from local project files").font(DashboardType.body).foregroundStyle(palette.green)
                                if shown.isEmpty {ContentUnavailableView("No projects",systemImage:"folder",description:Text("Open a local project in Codex or add a project folder or collection in Settings → Projects."))}
                                LazyVGrid(columns:[GridItem(.adaptive(minimum: min(300, max(190,geometry.size.width-(railPinned ? 204:48)-44))),spacing:14)],spacing:14) {
                                    ForEach(shown){ project in projectCard(project) }
                                }
                            }
                        }.padding(20).frame(maxWidth:1100).frame(maxWidth:.infinity)
                    }.id(searching ? "dashboard-search": "dashboard-home-"+section)
                }
                Divider()
                HStack(spacing:8){
                    Circle().fill(palette.green).frame(width:7,height:7)
                    Text("Local files only").font(DashboardType.caption.weight(.medium))
                    Spacer()
                    if let date=store.lastRefresh {Text("Refreshed "+date.formatted(date:.omitted,time:.shortened)).font(DashboardType.caption)}
                }.padding(.horizontal,16).padding(.vertical,9).foregroundStyle(palette.muted)
            }.foregroundStyle(palette.text).background(palette.paper)
            .padding(.leading,railPinned ? 204:48)
            .disabled(document != nil || gallery != nil || buildDetail != nil)
            .overlay(alignment:.leading) {
                railOverlay
            }
        }.frame(minWidth:railPinned ? 624:468,minHeight:420).font(DashboardType.body)
        .background(DashboardSmoothScrollHost(enabled:store.smoothWheelEnabled).frame(width:1,height:1).allowsHitTesting(false))
        .background(DashboardInitialFocusHost().frame(width:0,height:0).allowsHitTesting(false))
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
            }
        }.onDisappear{recordSession(immediate:true);if autoRefresh{store.stop()}}
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)){_ in recordSession(immediate:true)}
        .onChange(of:railPinned){_,_ in recordSession(immediate:true)}
        .onChange(of:tab){_,_ in recordSession(immediate:true)}
        .onChange(of:projectMediaModes){_,_ in recordSession(immediate:true)}
        .onChange(of:selected){old,new in
            if old != nil && old != new {
                Task{await ThumbnailLoader.grid.purge();await ThumbnailLoader.gallery.purge()}
            }
        }
        .onChange(of:store.projects){_,new in
            reconcileTabs(new)
        }
        // An empty first scan does not change projects from its initial [].
        // Reconcile only after discovery, not on launch before roots are known.
        .onChange(of:store.lastRefresh){old,new in
            if old==nil,new != nil {reconcileTabs(store.projects)}
        }
        .overlay {
            if let project=previewProject, let file=document {
                GeometryReader { geometry in
                    ZStack {
                        Color.black.opacity(0.48).onTapGesture {closePreview()}
                        MaximisablePreview(container:geometry.size,initial:CGSize(width:850,height:850),minimum:CGSize(width:360,height:300),palette:palette,maximised:previewMaximised){
                            ProjectDocument(file:file,project:project,palette:palette,done:{closePreview()},openProject:openPreviewProject,query:previewQuery,changeEntry:previewChangeEntry,reviewVisit:store.reviewVisit(project),reviewSnapshots:store.reviewSnapshots,
                                            markSeen:store.canReview(file,in:project) ? {store.markFileSeen(file,in:project)}:nil,
                                            seen:!store.needsReview(file,in:project),savingReview:store.reviewingFiles[project.id]==file.id,
                                            reviewDisabled:store.snapshotBootstrapping || store.clearingSnapshots || store.reviewingProjects.contains(project.id),maximised:previewMaximised,toggleMaximise:togglePreviewMaximised)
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
                                if store.canReview(requested,in:project) {
                                    HStack{Spacer();fileSeenButton(requested,in:project)}
                                }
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
                            if store.canReview(session.current,in:project) {
                                HStack{Spacer();fileSeenButton(session.current,in:project)}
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
                        if selected != nil {Button{selectRailTab(nil)} label:{Image(systemName:"chevron.left")}.help("All projects").accessibilityLabel("All projects")}
                        VStack(alignment:.leading,spacing:2){
                            ViewThatFits(in:.horizontal) {
                                Text("Studio Dashboard").font(.system(size:22,weight:.bold,design:.rounded)).fixedSize(horizontal:true,vertical:false)
                                Text("Dashboard").font(.system(size:19,weight:.bold,design:.rounded)).lineLimit(1).minimumScaleFactor(0.75)
                            }
                            Text(showingHelp ? "Help & shortcuts" : (project?.name ?? "\(store.projects.count) projects · favourites first")).font(DashboardType.caption).foregroundStyle(palette.muted).lineLimit(1)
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
            if selected == nil {
                HStack(spacing:8) {
                    Image(systemName:"magnifyingglass").foregroundStyle(palette.muted)
                    // The AppKit rounded field paints its native focus ring above sibling overlays.
                    // Keep the native editable field and FocusState, but draw its rounded
                    // border within the content layer so the solid floating rail occludes it.
                    TextField("Search projects, files and documents",text:$search)
                        .textFieldStyle(.plain).font(DashboardType.body).controlSize(.large)
                        .focused($searchFocused).focusEffectDisabled()
                        .padding(.horizontal,7).frame(height:27)
                        .background(Color(nsColor:.textBackgroundColor),in:RoundedRectangle(cornerRadius:7))
                        .background(DashboardSearchDismissHost(enabled:searchFocused,dismiss:{searchFocused=false}).allowsHitTesting(false))
                        .overlay(RoundedRectangle(cornerRadius:7)
                            .strokeBorder(searchFocused ? Color.accentColor:Color(nsColor:.separatorColor),lineWidth:searchFocused ? 2:1)
                            .allowsHitTesting(false))
                    if searching {Button{search=""}label:{Image(systemName:"xmark.circle.fill")}.buttonStyle(.borderless).accessibilityLabel("Clear search")}
                    Toggle("Include history",isOn:Binding(get:{store.includeHistory},set:{store.setHistory($0)})).toggleStyle(.checkbox).font(DashboardType.caption)
                }
                if !searching {
                    browseTabs
                }
            }
        }.padding(13)
    }

    private var railOverlay:some View {
        let items:[DashboardRailItem]=projectTabs.ids.compactMap { id in
            if id==DashboardTabSession.helpID{return .help}
            guard let project=store.projects.first(where:{$0.id==id}) else{return nil}
            return DashboardRailItem(project,custom:store.projectIconOverride(id))
        }
        return DashboardRailOverlay(items:items,selected:selected,pinned:Binding(get:{store.railPinned},set:{store.setRailPinned($0)}),
                                    enabled:document == nil && gallery == nil && buildDetail == nil,
                                    onSelect:selectRailTab,onClose:closeProjectTab,onStep:stepRailTab,
                                    onReorder:{id,boundary in projectTabs.reorder(id,before:boundary);recordSession(immediate:true)})
    }
    private func selectRailTab(_ id:String?) {
        if id==DashboardTabSession.helpID {closePreview();projectTabs.open(DashboardTabSession.helpID);recordSession(immediate:true)}
        else if let id,let project=store.projects.first(where:{$0.id==id}) {goToProject(project)}
        else if id==nil {closePreview();projectTabs.home();recordSession(immediate:true)}
    }
    private func stepRailTab(_ step:Int) {
        if let target=projectTabs.wheelDestination(step) {selectRailTab(target)}
    }
    private func closeProjectTab(_ id:String){
        if selected==id {closePreview()}
        projectTabs.close(id);projectMediaModes.removeValue(forKey:id);recordSession(immediate:true)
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
    private func projectIcon(_ p:LocalProject,size:CGFloat)->some View {
        Image(nsImage:DashboardProjectIcons.image(DashboardRailItem(p,custom:store.projectIconOverride(p.id))))
            .resizable().scaledToFit().frame(width:size,height:size).accessibilityHidden(true)
    }
    func projectCard(_ p:LocalProject)->some View {
        let count=store.unread(p)
        // The primary button includes every pixel of the padded card. Separate
        // overlay buttons intercept only their own star/badge hit regions.
        return Button{goToProject(p)}label:{
            VStack(alignment:.leading,spacing:9){
                HStack{
                    projectIcon(p,size:26)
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
            .contextMenu {
                Button("Choose project icon…"){store.chooseProjectIcon(p)}
                if store.projectIconOverride(p.id) != nil {Button("Reset project icon"){store.resetProjectIcon(p.id)}}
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
    private func fileSeenButton(_ file:LocalFile,in project:LocalProject)->some View {
        FileSeenButton(fileName:file.name,seen:!store.needsReview(file,in:project),
                       saving:store.reviewingFiles[project.id]==file.id,
                       disabled:store.snapshotBootstrapping || store.clearingSnapshots || store.reviewingProjects.contains(project.id),
                       palette:palette,action:{store.markFileSeen(file,in:project)})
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
                Button(store.reviewingProjects.contains(p.id) ? "Saving review…" : "Mark all as seen"){
                    store.markChangesSeen(p);changesExpanded=false
                }.controlSize(.small).disabled(store.snapshotBootstrapping || store.clearingSnapshots || store.reviewingProjects.contains(p.id))
                    .help("Save a bounded local text baseline and clear this project’s new and updated file badges")
            }
            if changes.isEmpty {
                Text("No recognised files yet.").font(DashboardType.caption).foregroundStyle(palette.muted)
            }
            LazyVStack(alignment:.leading,spacing:6){
                ForEach(displayed){change in
                    let entry=change.entry
                    HStack(spacing:8){
                    Button{openEntry(entry,changeEntry:change.opensReviewChanges)}label:{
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
                        .help(change.opensReviewChanges ? "Open this document’s changes since last review" : "Open file")
                        fileSeenButton(entry.file,in:p)
                    }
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
                projectIcon(p,size:40).contextMenu{
                    Button("Choose project icon…"){store.chooseProjectIcon(p)}
                    if store.projectIconOverride(p.id) != nil{Button("Reset project icon"){store.resetProjectIcon(p.id)}}
                }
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

/// Standard single macOS Settings scene. It shares the same store as the
/// main Dashboard window so toolbar controls and settings never diverge.
private struct DashboardSettings:View {
    @ObservedObject var store:PassiveStore
    @PassiveState private var confirmClearSnapshots=false
    private func explanation(_ text:String)->some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }
    var body:some View {
        TabView {
            Form {
                Section("Startup") {
                    Toggle("Restore previous session on launch",isOn:Binding(get:{store.restoresSession},set:{store.setRestoresSession($0)}))
                    explanation("Reopen your tabs, selected page and scroll positions. Turn off to start at Home. Your projects, favourites and test marks are unchanged.")
                }
                Section("Scrolling") {
                    Toggle("Smooth mouse-wheel scrolling",isOn:Binding(get:{store.smoothWheelEnabled},set:{store.setSmoothWheelEnabled($0)}))
                    explanation("Animate physical wheel notches in the page. Trackpad scrolling remains native, and Reduce Motion is respected.")
                }
                Section("Document review snapshots") {
                    explanation("One small text revision per recognised document; at most 32 MiB locally. No media, builds or archived HISTORY copies.")
                    Button(store.clearingSnapshots ? "Clearing…" : "Clear saved text snapshots…"){confirmClearSnapshots=true}
                        .disabled(store.snapshotsBusy)
                        .confirmationDialog("Clear saved review text?",isPresented:$confirmClearSnapshots,titleVisibility:.visible){
                            Button("Clear snapshots",role:.destructive){store.clearReviewSnapshots()}
                            Button("Cancel",role:.cancel){}
                        } message:{Text("Existing review marks stay unchanged, but previous text comparisons are unavailable until new snapshots are established. Project files are not modified.")}
                }
            }.formStyle(.grouped)
                .tabItem {Label("General",systemImage:"gearshape")}
            Form {
                Section("Theme") {
                    Picker("Appearance",selection:Binding(get:{store.theme},set:{store.setTheme($0)})) {
                        Text("Auto (System)").tag(DashboardTheme.auto)
                        Text("Light").tag(DashboardTheme.light)
                        Text("Dark").tag(DashboardTheme.dark)
                    }.pickerStyle(.segmented)
                    explanation("Auto follows the macOS appearance. This also updates the toolbar appearance menu.")
                }
                Section("Navigation") {
                    Picker("Tab rail",selection:Binding(get:{store.railPinned},set:{store.setRailPinned($0)})) {
                        Text("Auto-expand").tag(false);Text("Pinned").tag(true)
                    }.pickerStyle(.segmented)
                    explanation("Auto-expand opens the rail on hover. Pinned keeps the full rail visible. The pin button and this setting stay in sync.")
                }
            }.formStyle(.grouped)
                .tabItem {Label("Appearance",systemImage:"circle.lefthalf.filled")}
            Form {
                Section("Discovery") {
                    Toggle("Discover Codex projects",isOn:Binding(get:{store.autoDiscoverCodex},set:{store.setAutoDiscoverCodex($0)}))
                    LabeledContent("Default collection") {
                        Text(store.root.path).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    explanation("Immediate subfolders of the default collection are always discovered. Codex discovery reads local registered roots only. \(store.codexDiscoveryStatus).")
                }
                Section("Project folders") {
                    if store.customFolders.isEmpty {explanation("No additional project folders.")}
                    ForEach(store.customFolders,id:\.self){path in folderRow(path,collection:false)}
                    Button("Add project folder…"){store.addProjectFolder()}
                }
                Section("Project collections") {
                    if store.collectionFolders.isEmpty {explanation("No additional collections.")}
                    ForEach(store.collectionFolders,id:\.self){path in folderRow(path,collection:true)}
                    Button("Add project collection…"){store.addProjectFolder(collection:true)}
                    explanation("A collection contains immediate project folders. Removing a source only removes it from discovery, not from disk.")
                }
            }.formStyle(.grouped)
                .tabItem {Label("Projects",systemImage:"folder")}
        }.frame(width:560,height:430)
    }
    private func folderRow(_ path:String,collection:Bool)->some View {
        HStack {
            Text(path).lineLimit(2).textSelection(.enabled)
            Spacer()
            Button{store.removeProjectFolder(path,collection:collection)}label:{
                Image(systemName:"minus.circle").foregroundStyle(.secondary)
            }.buttonStyle(.borderless)
                .accessibilityLabel("Remove "+path)
                .help("Remove from discovery (keep files on disk)")
        }
    }
}

@main struct PassiveDashboard:App {
    #if DASHBOARD_TEST_BUILD
    private static var fixture:URL? {
        let args=CommandLine.arguments
        if let i=args.firstIndex(of:"--rail-fixture"),args.count>i+1 {
            return URL(fileURLWithPath:args[i+1],isDirectory:true)
        }
        if let path=Bundle.main.infoDictionary?["DashboardTestFixture"] as? String {
            return URL(fileURLWithPath:path,isDirectory:true)
        }
        return nil
    }
    @StateObject private var store=PassiveStore(root:Self.fixture ?? ProjectScanner.defaultRoot,fixtureOnly:Self.fixture != nil)
    #else
    @StateObject private var store=PassiveStore()
    #endif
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
        WindowGroup{
            #if DASHBOARD_TEST_BUILD
            PassiveHome(store:store,autoRefresh:Self.fixture==nil,persistSession:true)
                .environment(\.colorScheme,store.resolvedScheme)
                .task {if Self.fixture != nil {store.loadRailFixture()}}
            #else
            PassiveHome(store:store).environment(\.colorScheme,store.resolvedScheme)
            #endif
        }.defaultSize(width:900,height:720)
        Settings {
            DashboardSettings(store:store).environment(\.colorScheme,store.resolvedScheme)
        }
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
