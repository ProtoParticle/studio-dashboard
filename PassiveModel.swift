import Foundation
import UniformTypeIdentifiers
import CoreServices
import SQLite3
import Darwin

/// Normal previews are centred and bounded; maximised previews fill the content area.
enum PreviewSizing {
    static func bounded(_ desired:CGSize,minimum:CGSize,in container:CGSize)->CGSize {
        let maxWidth=max(1,container.width-26),maxHeight=max(1,container.height-26)
        return CGSize(width:min(maxWidth,max(min(minimum.width,maxWidth),desired.width)),
                      height:min(maxHeight,max(min(minimum.height,maxHeight),desired.height)))
    }
    static func size(_ desired:CGSize,minimum:CGSize,in container:CGSize,maximised:Bool)->CGSize {
        maximised ? CGSize(width:max(1,container.width),height:max(1,container.height)) : bounded(desired,minimum:minimum,in:container)
    }
}

/// Tabs retain small local view state, never mounted project views or decoded media.
/// Curve for a physical mouse's discrete wheel notches. Continuous trackpad
/// gestures stay native. An ease-out starts promptly and settles in 170 ms.
enum DashboardContentScrollCurve {
    static let duration:Double=0.17
    static func showTopButton(offset:CGFloat)->Bool {offset.isFinite && offset>=450}
    static func distance(delta:CGFloat,line:CGFloat,viewport:CGFloat)->CGFloat {
        let amount=delta*max(36,line)
        let limit=max(40,viewport*0.9)
        return min(limit,max(-limit,amount))
    }
    static func position(from:CGFloat,to:CGFloat,progress:Double)->CGFloat {
        let t=min(1,max(0,progress))
        return from+(to-from)*CGFloat(1-pow(1-t,3))
    }
}
struct DashboardWheelStepper {
    private var accumulated:CGFloat=0
    private var lastStep:TimeInterval = -.infinity
    mutating func step(delta:CGFloat,precise:Bool,momentum:Bool,begin:Bool,end:Bool,time:TimeInterval)->Int? {
        if momentum {return nil}
        if begin {accumulated=0;lastStep = -.infinity}
        if end {accumulated=0;return nil}
        guard delta.isFinite,delta != 0 else{return nil}
        if !precise {accumulated=0;return delta<0 ? 1:-1}
        if accumulated*delta<0 {accumulated=0}
        accumulated += delta
        guard abs(accumulated)>=26,time-lastStep>=0.14 else{return nil}
        let direction=accumulated<0 ? 1:-1
        accumulated=0;lastStep=time
        return direction
    }
}
/// A separate, versioned preference stores only tab identity and view coordinates.
struct DashboardTabSession:Codable,Equatable {
    static let key="PassiveDashboard.tabs.v1"
    static let helpID="dashboard-help"
    var ids:[String]=[]
    var selected:String?
    var offsets:[String:CGFloat]=[:]
    var expanded:Set<String>=[]
    var homeOffsets:[String:CGFloat]=[:]
    var homeSection="Projects"
    var railPinned=false
    var mediaModes:[String:String]=[:]
    static func load(_ defaults:UserDefaults = .standard)->Self {
        guard let data=defaults.data(forKey:key),data.count<=1_000_000,
              let decoded=try? JSONDecoder().decode(Self.self,from:data) else{return Self()}
        return decoded
    }
    static func launch(restoring:Bool,_ defaults:UserDefaults = .standard)->Self {
        restoring ? load(defaults):Self()
    }
    func save(_ defaults:UserDefaults = .standard) {
        if let data=try? JSONEncoder().encode(self),data.count<=1_000_000 {defaults.set(data,forKey:Self.key)}
    }
}
/// A restrained semantic fallback for familiar categories when no local icon
/// exists. Name tokens only (not user paths, registry content, or an AI model).
enum DashboardProjectIconKind:Equatable {
    case farm,initials
    static func kind(for title:String)->Self {
        let words=Set(title.lowercased().split(whereSeparator:{!$0.isLetter && !$0.isNumber}).map(String.init))
        return words.isDisjoint(with:["farm","farms","farming","farmyard","ranch","agriculture","homestead"]) ? .initials:.farm
    }
}
struct ProjectTabState {
    private(set) var ids:[String] = []
    private(set) var selected:String?
    private final class ScrollMemory {var values:[String:CGFloat]=[:];var home:[String:CGFloat]=[:]}
    private let memory=ScrollMemory()
    var offsets:[String:CGFloat] {memory.values}
    var homeOffsets:[String:CGFloat] {memory.home}
    private(set) var expanded:Set<String> = []
    init(initial:String?=nil) {
        if let initial {open(initial)}
    }
    init(restoring session:DashboardTabSession) {
        // Preserve order, reject malformed/duplicate keys, clamp invalid coordinates.
        var seen=Set<String>()
        ids=session.ids.filter{ !$0.isEmpty && ($0==DashboardTabSession.helpID || $0.hasPrefix("/")) && seen.insert($0).inserted }
        selected=session.selected.flatMap{ids.contains($0) ? $0:nil}
        for id in ids {if let offset=session.offsets[id] {setOffset(offset,for:id)}}
        expanded=session.expanded.intersection(ids)
        for (key,offset) in session.homeOffsets {setHomeOffset(offset,for:key)}
    }
    func snapshot(homeSection:String,railPinned:Bool,mediaModes:[String:String])->DashboardTabSession {
        DashboardTabSession(ids:ids,selected:selected,offsets:offsets,expanded:expanded,homeOffsets:homeOffsets,
                            homeSection:homeSection,railPinned:railPinned,mediaModes:mediaModes.filter{ids.contains($0.key)})
    }
    mutating func open(_ id:String,showChanges:Bool=false) {
        if !ids.contains(id) {ids.append(id);memory.values.removeValue(forKey:id)}
        selected=id
        if showChanges {expanded.insert(id)}
    }
    mutating func home(){selected=nil}
    /// Insert at the indicated boundary of the original project list. Home is not in ids.
    mutating func reorder(_ id:String,before boundary:Int) {
        guard let source=ids.firstIndex(of:id),boundary>=0,boundary<=ids.count else{return}
        let destination=boundary-(source<boundary ? 1:0)
        guard destination != source else{return}
        ids.remove(at:source)
        ids.insert(id,at:destination)
    }
    /// Outer nil: at edge/no move. Inner nil: select permanent Home.
    func wheelDestination(_ step:Int)->String?? {
        let index=selected.flatMap{ids.firstIndex(of:$0)}.map{$0+1} ?? 0
        let next=max(0,min(ids.count,index+step))
        guard next != index else{return nil}
        return .some(next==0 ? nil:ids[next-1])
    }
    mutating func close(_ id:String) {
        guard let index=ids.firstIndex(of:id) else{return}
        ids.remove(at:index)
        memory.values.removeValue(forKey:id);expanded.remove(id)
        if selected==id {selected=ids.isEmpty ? nil:ids[min(index,ids.count-1)]}
    }
    mutating func reconcile(_ available:Set<String>) {
        // Help is a local utility tab, not a project discovered on disk.
        for id in ids where id != DashboardTabSession.helpID && !available.contains(id) {close(id)}
    }
    func setOffset(_ offset:CGFloat,for id:String) {
        if ids.contains(id),offset.isFinite {memory.values[id]=max(0,offset)}
    }
    func setHomeOffset(_ offset:CGFloat,for section:String) {
        guard ["Projects","Recent activity","Favourites","Review"].contains(section),offset.isFinite else{return}
        memory.home[section]=max(0,offset)
    }
    mutating func setChanges(_ open:Bool,for id:String) {
        guard ids.contains(id) else{return}
        if open {expanded.insert(id)} else {expanded.remove(id)}
    }
}

struct LocalFile: Identifiable, Equatable, Sendable {
    let url: URL
    let modified: Date
    let bytes: Int
    var build: BuildMetadata? = nil
    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var prettyName: String { url.deletingPathExtension().lastPathComponent }
}

/// Cheap build markers read only from a known bundle, never launch or hash it.
/// The stamp distinguishes ordinary rebuilds, even with unchanged version numbers.
struct BuildMetadata: Equatable, Sendable {
    let version: String?
    let number: String?
    let stamp: String
    var label:String {
        if let version,let number {return "Version \(version) · Build \(number)"}
        if let version {return "Version "+version}
        if let number {return "Build "+number}
        return "Version not supplied"
    }
}
struct BuildReview: Codable, Equatable, Sendable {
    let stamp:String
    let tested:Date
}
struct ProjectVisit: Codable, Equatable, Sendable {
    let date:Date
    let files:[String:String]
    // Optional, so older preferences still decode. Project-wide reviews use date;
    // individual reviews preserve the timestamps of all other acknowledged files.
    var fileDates:[String:Date]? = nil
    func reviewedAt(_ file:LocalFile,in project:LocalProject)->Date? {
        let relative=Self.key(file,in:project)
        guard files[relative] != nil else{return nil}
        return fileDates?[relative] ?? date
    }
    static func fingerprint(_ file:LocalFile)->String {
        "\(file.modified.timeIntervalSinceReferenceDate)|\(file.bytes)|"+(file.build?.stamp ?? "")
    }
    // Retain the exact historical badge key encoding for existing preferences.
    static func key(_ file:LocalFile,in project:LocalProject)->String {
        String(file.id.dropFirst(project.id.count+1))
    }
    static func current(_ project:LocalProject)->[String:String] {
        var result=[String:String]()
        for file in project.documents.filter({$0.name.uppercased() != "HISTORY.MD"}) + project.builds + project.media {
            let relative=key(file,in:project)
            result[relative]=fingerprint(file)
        }
        return result
    }
    func changes(in project:LocalProject)->Int {
        Self.current(project).filter{files[$0.key] != $0.value}.count
    }
}
enum DashboardTheme:String,Codable,CaseIterable {
    case auto="Auto",dark="Dark",light="Light"
    var symbol:String {switch self{case .auto:return "circle.lefthalf.filled";case .dark:return "moon.fill";case .light:return "sun.max.fill"}}
    func resolvedDark(systemDark:Bool)->Bool {
        switch self {case .auto:return systemDark;case .dark:return true;case .light:return false}
    }
}
struct DashboardPreferences: Codable, Equatable {
    var favouriteIDs:Set<String>=[]
    var reviews:[String:BuildReview]=[:]
    // Optional for backwards-compatible decoding of v0.17 preferences.
    var visits:[String:ProjectVisit]? = nil
    // One-time migration marker; actual document bytes are kept separately, never in preferences.
    var reviewSnapshotSchema:Int? = nil
    var theme:DashboardTheme? = nil
    var discoverCodex:Bool? = nil
    var customProjectPaths:[String]? = nil
    var projectCollectionPaths:[String]? = nil
    // Optional so all previous app preference payloads decode unchanged.
    var restoreSessionOnLaunch:Bool? = nil
    var smoothMouseWheel:Bool? = nil
    var pinTabRail:Bool? = nil
    var restoresSession:Bool {restoreSessionOnLaunch ?? true}
    var smoothWheelEnabled:Bool {smoothMouseWheel ?? true}
    func resolvedRailPinned(legacy:Bool)->Bool {pinTabRail ?? legacy}
    mutating func initializeVisits(_ projects:[LocalProject],at date:Date=Date()) {
        guard visits==nil else{return}
        visits=[:]
        for project in projects {view(project,at:date)}
    }
    mutating func view(_ project:LocalProject,at date:Date=Date()) {
        if visits==nil {visits=[:]}
        visits?[project.id]=ProjectVisit(date:date,files:ProjectVisit.current(project))
    }
    func canReview(_ file:LocalFile,in project:LocalProject)->Bool {
        // Membership is restricted to the scanner's recognised review entries.
        (project.documents.filter{$0.name.uppercased() != "HISTORY.MD"}+project.builds+project.media).contains{$0.id==file.id}
    }
    func needsReview(_ file:LocalFile,in project:LocalProject)->Bool {
        guard canReview(file,in:project) else{return false}
        return visits?[project.id]?.files[ProjectVisit.key(file,in:project)] != ProjectVisit.fingerprint(file)
    }
    @discardableResult mutating func view(_ file:LocalFile,in project:LocalProject,at date:Date=Date())->Bool {
        guard needsReview(file,in:project) else{return false}
        if visits==nil {visits=[:]}
        let previous=visits?[project.id], key=ProjectVisit.key(file,in:project)
        var files=previous?.files ?? [:], dates=previous?.fileDates ?? [:]
        // Acknowledge the exact displayed revision, never a later disk revision.
        files[key]=ProjectVisit.fingerprint(file);dates[key]=date
        visits?[project.id]=ProjectVisit(date:previous?.date ?? date,files:files,fileDates:dates)
        return true
    }
    func changes(in project:LocalProject)->Int? {visits?[project.id]?.changes(in:project)}
    /// The same saved fingerprints that drive the card badge; no additional disk reads.
    func changeList(in project:LocalProject)->[ProjectFileChange] {
        let baseline=visits?[project.id]?.files ?? [:]
        let current=ProjectVisit.current(project)
        return RecentFile.entries([project]).compactMap { entry in
            let relative=ProjectVisit.key(entry.file,in:project)
            guard let stamp=current[relative],baseline[relative] != stamp else{return nil}
            return ProjectFileChange(entry:entry,kind:baseline[relative]==nil ? .new:.updated)
        }
    }
    func reviewQueue(_ recent:[RecentFile])->[RecentFile] {
        let candidates=recent.filter{$0.kind == .build && state($0.file) != .tested}
        return candidates.filter{state($0.file) == .changed}+candidates.filter{state($0.file) == .notMarked}
    }
    static let key="PassiveDashboard.preferences.v1"
    static func load(_ defaults:UserDefaults = .standard)->Self {
        guard let data=defaults.data(forKey:key),let result=try? JSONDecoder().decode(Self.self,from:data) else{return Self()}
        return result
    }
    func save(_ defaults:UserDefaults = .standard) {
        if let data=try? JSONEncoder().encode(self){defaults.set(data,forKey:Self.key)}
    }
    mutating func toggle(_ id:String) {
        if favouriteIDs.contains(id){favouriteIDs.remove(id)}else{favouriteIDs.insert(id)}
    }
    mutating func mark(_ file:LocalFile,at date:Date=Date()) {
        guard let stamp=file.build?.stamp else{return}
        reviews[file.id]=BuildReview(stamp:stamp,tested:date)
    }
    func state(_ file:LocalFile)->BuildReviewState {
        guard let record=reviews[file.id] else{return .notMarked}
        return file.build?.stamp==record.stamp ? .tested:.changed
    }
}
enum BuildReviewState:String {
    case notMarked="Not marked tested",tested="Marked tested",changed="Changed since test"
    var symbol:String {switch self {case .notMarked:return "circle.dashed";case .tested:return "checkmark.circle.fill";case .changed:return "exclamationmark.circle.fill"}}
}
enum ProjectChangeKind:String,Equatable,Sendable {
    case new="New",updated="Updated"
}
struct ProjectFileChange:Identifiable,Equatable,Sendable {
    let entry:RecentFile
    let kind:ProjectChangeKind
    var id:String {entry.id}
    var opensReviewChanges:Bool {kind == .updated && (entry.kind == .document || entry.kind == .history)}
}
struct RecentFile:Identifiable,Equatable,Sendable {
    let projectID:String
    let projectName:String
    let file:LocalFile
    let kind:LocalSearchKind
    var id:String {kind.rawValue+":"+file.id}
    static func entries(_ projects:[LocalProject])->[RecentFile] {
        var result=[Self]()
        for p in projects {
            result += p.documents.map{Self(projectID:p.id,projectName:p.name,file:$0,kind:$0.name.uppercased()=="HISTORY.MD" ? .history:.document)}
            result += p.builds.map{Self(projectID:p.id,projectName:p.name,file:$0,kind:.build)}
            result += p.media.map{Self(projectID:p.id,projectName:p.name,file:$0,kind:.media)}
        }
        return result.sorted { if $0.file.modified != $1.file.modified {return $0.file.modified>$1.file.modified};return $0.id<$1.id }
    }
}
extension ProjectScanner {
    static func buildFile(_ url:URL,under root:URL,directory:Bool=false)->LocalFile? {
        guard var result=file(url,under:root,directory:directory) else{return nil}
        let fm=FileManager.default
        var markers=[url]
        var version:String?,number:String?
        if directory {
            let plist=url.appendingPathComponent("Contents/Info.plist")
            markers.append(plist)
            if safe(plist,under:root), let info=file(plist,under:root),info.bytes<1_000_000,
               let data=try? Data(contentsOf:plist),let dict=(try? PropertyListSerialization.propertyList(from:data,format:nil)) as? [String:Any] {
                version=dict["CFBundleShortVersionString"] as? String
                number=dict["CFBundleVersion"] as? String
                if let executable=dict["CFBundleExecutable"] as? String,!executable.contains("/"),!executable.isEmpty {
                    markers.append(url.appendingPathComponent("Contents/MacOS/"+executable))
                }
            }
            for path in ["Contents/_CodeSignature/CodeResources","Contents/Resources/Data/globalgamemanagers","Contents/Resources/Data/data.unity3d","Contents/Resources/Data/Managed/Assembly-CSharp.dll","Contents/Resources/Data/level0","Contents/Resources/Data/resources.assets","Contents/Frameworks/UnityPlayer.dylib"] {
                markers.append(url.appendingPathComponent(path))
            }
        }
        var signatures=[String](),modified=result.modified
        for marker in markers {
            guard safe(marker,under:root),let attrs=try? fm.attributesOfItem(atPath:marker.path) else{continue}
            let date=attrs[.modificationDate] as? Date ?? .distantPast
            modified=max(modified,date)
            signatures.append("\(marker.path)|\(date.timeIntervalSinceReferenceDate)|\(attrs[.size] ?? 0)|\(attrs[.systemFileNumber] ?? 0)")
        }
        result=LocalFile(url:url,modified:modified,bytes:result.bytes,build:BuildMetadata(version:version,number:number,stamp:signatures.joined(separator:"\n")))
        return result
    }
    /// Logical size of bundle contents, off the main thread; skip links and never follow outside.
    static func buildSize(_ file:LocalFile,under root:URL)->Int64? {
        guard safe(file.url,under:root) else{return nil}
        if file.url.pathExtension.lowercased() != "app" {return Int64(file.bytes)}
        let keys:[URLResourceKey]=[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]
        var failed=false
        guard let it=FileManager.default.enumerator(at:file.url,includingPropertiesForKeys:keys,options:[],errorHandler:{_,_ in failed=true;return false}) else{return nil}
        var size:Int64=0
        for case let url as URL in it {
            if Task.isCancelled{return nil}
            guard let v=try? url.resourceValues(forKeys:Set(keys)) else{return nil}
            if v.isSymbolicLink==true {it.skipDescendants();continue}
            if v.isRegularFile==true {size+=Int64(v.fileSize ?? 0)}
        }
        return failed ? nil:size
    }
}
actor BuildSizeCache {
    static let shared=BuildSizeCache()
    private var values=[String:(String,Int64)]()
    func size(_ file:LocalFile,root:URL)->Int64? {
        guard let stamp=file.build?.stamp else{return nil}
        if let entry=values[file.id],entry.0==stamp{return entry.1}
        guard let value=ProjectScanner.buildSize(file,under:root) else{return nil}
        if values.count>256 {values.removeAll()}
        values[file.id]=(stamp,value)
        return value
    }
}

struct GitSummary: Equatable, Sendable {
    let label: String
    let checked: Date
}
struct LocalProject: Identifiable, Equatable, Sendable {
    let root: URL
    let documents: [LocalFile]
    let builds: [LocalFile]
    let media: [LocalFile]
    let summary: String
    let git: GitSummary?
    var registeredName:String? = nil
    var id: String { root.path }
    var name: String {
        registeredName ?? root.lastPathComponent.replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "_", with: " ").capitalized
    }
    var status: LocalFile? { documents.first { $0.name.uppercased() == "STATUS.MD" } }
    var modified: Date? { (documents.filter{$0.name.uppercased() != "HISTORY.MD"} + builds + media).map(\.modified).max() }
}

/// Only project names and directory paths are queried, never chats, sessions or tokens.
struct ProjectLocation:Equatable,Sendable {
    let root:URL
    var name:String? = nil
}
enum CodexProjectRegistry {
    static let defaultDirectory=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex",isDirectory:true)
    static func stateFile(in directory:URL)->URL? {
        let names=(try? FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey],options:[])) ?? []
        return names.compactMap{ url -> (Int,URL)? in
            let name=url.lastPathComponent
            guard name.hasPrefix("state_"),name.hasSuffix(".sqlite"),
                  let version=Int(name.dropFirst(6).dropLast(7)),
                  let v=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey]),
                  v.isRegularFile==true,v.isSymbolicLink != true else{return nil}
            return (version,url)
        }.max{$0.0<$1.0}?.1
    }
    static func read(_ database:URL)->[ProjectLocation]? {
        var db:OpaquePointer?
        guard sqlite3_open_v2(database.path,&db,SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX,nil)==SQLITE_OK,let db else {
            if let db {sqlite3_close(db)};return nil
        }
        defer{sqlite3_close(db)}
        sqlite3_busy_timeout(db,100)
        var query:OpaquePointer?
        let sql="SELECT p.name,r.path FROM projects p JOIN project_roots r ON p.id=r.project_id ORDER BY r.position,p.position LIMIT 1000"
        guard sqlite3_prepare_v2(db,sql,-1,&query,nil)==SQLITE_OK,let query else{return nil}
        defer{sqlite3_finalize(query)}
        var result=[ProjectLocation]()
        while true {
            let step=sqlite3_step(query)
            if step==SQLITE_DONE{return result}
            guard step==SQLITE_ROW else{return nil}
            guard let path=sqlite3_column_text(query,1) else{continue}
            let value=String(cString:path)
            guard value.hasPrefix("/") else{continue}
            let label=sqlite3_column_text(query,0).map{String(cString:$0)}
            result.append(ProjectLocation(root:URL(fileURLWithPath:value,isDirectory:true),name:label))
        }
    }
}
enum ProjectDiscovery {
    static func valid(_ raw:URL)->URL? {
        let u=raw.standardizedFileURL
        let home=FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        guard u.isFileURL,u.path != "/",u.path != home.path,
              !u.path.hasPrefix("/System/"),!u.path.hasPrefix("/Library/"),
              !u.path.hasPrefix("/private/etc/"),!u.path.hasPrefix("/usr/"),
              !u.path.hasPrefix("/Applications/"),!u.path.hasPrefix(home.appendingPathComponent("Library").path+"/"),
              !u.pathComponents.dropFirst().contains(where:{$0.hasPrefix(".")}),
              u.pathExtension.lowercased() != "app",
              let v=ProjectScanner.values(u),v.isDirectory==true,v.isSymbolicLink != true else{return nil}
        // Canonical path identity preserves existing favourites/reviews and deduplicates aliases.
        guard let resolved=realpath(u.path,nil) else{return nil}
        defer{free(resolved)}
        let canonical=URL(fileURLWithPath:String(cString:resolved),isDirectory:true)
        guard canonical.path != "/",canonical.path != home.path,
              !canonical.pathComponents.dropFirst().contains(where:{$0.hasPrefix(".")}),
              !canonical.path.hasPrefix(home.appendingPathComponent("Library").path+"/"),
              !canonical.path.hasPrefix("/System/"),!canonical.path.hasPrefix("/Library/"),
              !canonical.path.hasPrefix("/Applications/"),!canonical.path.hasPrefix("/usr/") else{return nil}
        return canonical
    }
    static func collectionRoots(container:URL,additional:[String])->[URL] {
        var byPath=[String:URL]()
        // The conventional default and manually selected collections use the same
        // canonical identity, so selecting a duplicate never creates another scan.
        if let base=valid(container) {byPath[base.path]=base}
        for path in additional where path.hasPrefix("/") {
            if let root=valid(URL(fileURLWithPath:path,isDirectory:true)) {byPath[root.path]=root}
        }
        return byPath.values.sorted{$0.path<$1.path}
    }
    static func locations(collectionRoots:[URL],registry:[ProjectLocation],custom:[String])->[ProjectLocation] {
        let collectionIDs=Set(collectionRoots.map(\.path))
        var byPath=[String:ProjectLocation]()
        for base in collectionRoots {
            for child in ProjectScanner.children(base) where ProjectScanner.safe(child,under:base) {
                // Collections themselves are not projects just because they are nested
                // in another collection; a registered or explicitly added root may still be.
                if let root=valid(child),!collectionIDs.contains(root.path) {
                    byPath[root.path]=ProjectLocation(root:root)
                }
            }
        }
        for item in registry {
            guard let root=valid(item.root) else{continue}
            let name=item.name?.trimmingCharacters(in:.whitespacesAndNewlines)
            if byPath[root.path]?.name==nil {
                byPath[root.path]=ProjectLocation(root:root,name:name?.isEmpty==false ? name:nil)
            }
        }
        for path in custom where path.hasPrefix("/") {
            if let root=valid(URL(fileURLWithPath:path,isDirectory:true)),byPath[root.path]==nil {
                byPath[root.path]=ProjectLocation(root:root)
            }
        }
        return byPath.values.sorted{$0.root.path<$1.root.path}
    }
    static func locations(container:URL,registry:[ProjectLocation],custom:[String],collections:[String]=[])->[ProjectLocation] {
        locations(collectionRoots:collectionRoots(container:container,additional:collections),registry:registry,custom:custom)
    }
    static func discover(container:URL,registryDirectory:URL=CodexProjectRegistry.defaultDirectory,auto:Bool,custom:[String],collections:[String]=[])->[ProjectLocation] {
        let registry=auto ? CodexProjectRegistry.stateFile(in:registryDirectory).flatMap{CodexProjectRegistry.read($0)} ?? [] : []
        return locations(container:container,registry:registry,custom:custom,collections:collections)
    }

}
enum ProjectScanner {
    static let documentNames = ["STATUS.md", "GOALS.md", "BRIEF.md", "HISTORY.md", "README.md", "GAME.md", "ART_DIRECTION.md", "ARCHITECTURE.md", "ROADMAP.md", "DECISIONS.md"]
    static let keys: Set<URLResourceKey> = [.isDirectoryKey,.isRegularFileKey,.isSymbolicLinkKey,.contentModificationDateKey,.fileSizeKey]
    static let imageExts: Set<String> = ["png","jpeg","jpg","heic","heif","webp","tiff","tif","bmp","avif"]
    static let videoExts: Set<String> = ["mov","mp4","m4v"]
    static let audioExts: Set<String> = ["wav","aiff","aif","mp3","m4a","aac","caf","flac"]
    static let quickLookExts: Set<String> = ["gif","svg","pdf","webm","mkv","avi","mpg","mpeg","wmv","ogg","opus","psd","exr","usdz","obj","glb","gltf"]
    static let mediaExts = imageExts.union(videoExts).union(audioExts).union(quickLookExts)
    static func mediaEligible(_ ext:String)->Bool {
        let ext=ext.lowercased()
        if mediaExts.contains(ext) {return true}
        guard let type=UTType(filenameExtension:ext) else{return false}
        return type.conforms(to:.image) || type.conforms(to:.movie) || type.conforms(to:.audio) || type.conforms(to:.pdf) || type.conforms(to:.threeDContent)
    }
    static func playerEligible(_ file:LocalFile)->Bool {
        videoExts.contains(file.url.pathExtension.lowercased()) || audioExts.contains(file.url.pathExtension.lowercased())
    }
    static let artifactExts: Set<String> = ["app","exe","dmg","pkg","zip"]
    static let defaultRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Projects", isDirectory:true)

    static func values(_ url: URL) -> URLResourceValues? { try? url.resourceValues(forKeys:keys) }
    static func safe(_ url: URL, under root: URL) -> Bool {
        let clean = url.standardizedFileURL.path
        let base = root.standardizedFileURL.path
        guard clean.hasPrefix(base + "/"), url.resolvingSymlinksInPath().standardizedFileURL.path == clean else { return false }
        return values(url)?.isSymbolicLink != true
    }
    static func file(_ url: URL, under root: URL, directory: Bool = false) -> LocalFile? {
        guard safe(url,under:root), let v = values(url), directory ? v.isDirectory == true : v.isRegularFile == true else { return nil }
        return LocalFile(url:url,modified:v.contentModificationDate ?? .distantPast,bytes:v.fileSize ?? 0)
    }
    static func children(_ url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at:url, includingPropertiesForKeys:Array(keys), options:[.skipsHiddenFiles])) ?? []
    }
    static func read(_ file: LocalFile, under root: URL, limit: Int = 2_000_000) -> String? {
        guard let checked = self.file(file.url,under:root), checked.bytes <= limit,
              let handle = try? FileHandle(forReadingFrom:file.url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount:limit+1), data.count <= limit else { return nil }
        return String(data:data,encoding:.utf8)
    }
    static func snippet(_ file: LocalFile?, under root: URL) -> String {
        guard let file, let value = read(file,under:root,limit:256_000) else { return "No readable STATUS.md yet." }
        let lines=value.components(separatedBy:.newlines)
        // Prefer an explicitly named current next section, never invent a live status.
        if let index=lines.firstIndex(where:{ line in
            let lower=line.trimmingCharacters(in:.whitespaces).lowercased()
            return lower.hasPrefix("## next") || lower.hasPrefix("## current focus")
        }) {
            let candidates=lines.dropFirst(index+1).prefix(while:{ !$0.hasPrefix("#") })
            if let first=candidates.first(where:{ !$0.trimmingCharacters(in:.whitespaces).isEmpty }) {
                return shorten(first.trimmingCharacters(in:.whitespaces))
            }
        }
        return shorten(lines.first(where:{ !$0.trimmingCharacters(in:.whitespaces).isEmpty && !$0.hasPrefix("#") }) ?? "STATUS.md contains no summary.")
    }
    static func shorten(_ text:String)->String {
        guard text.count>260 else{return text}
        let part=text.prefix(257)
        if let end=part.lastIndex(where:{$0.isWhitespace}) {return String(part[..<end])+"…"}
        return String(part)+"…"
    }
    static func mostRecent(_ left: LocalFile,_ right: LocalFile) -> Bool {
        left.modified == right.modified ? left.url.path < right.url.path : left.modified > right.modified
    }
    static func scan(_ root: URL, previous: [LocalProject] = [], checkGit: Bool = false) -> [LocalProject] {
        let base=root.standardizedFileURL.resolvingSymlinksInPath()
        let locations=children(base).filter{safe($0,under:base) && values($0)?.isDirectory==true && $0.pathExtension.lowercased() != "app"}.map{ProjectLocation(root:$0)}
        return scanLocations(locations,previous:previous,checkGit:checkGit)
    }
    static func scanLocations(_ locations:[ProjectLocation],previous:[LocalProject]=[],checkGit:Bool=false)->[LocalProject] {
        locations.map { location in
                let directory=location.root
                let entries=children(directory)
                let docs=documentNames.compactMap{ name in
                    entries.first { $0.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame }.flatMap { file($0,under:directory) }
                }
                let known = Dictionary(grouping:entries,by:{$0.lastPathComponent.lowercased()})
                var builds=[LocalFile](),media=[LocalFile]()
                func collect(_ url: URL, depth: Int, forBuilds: Bool) {
                    guard safe(url,under:directory), let v=values(url) else { return }
                    let ext=url.pathExtension.lowercased(), lower=url.lastPathComponent.lowercased()
                    if v.isDirectory == true {
                        if forBuilds && ext == "app" {
                            if let item=buildFile(url,under:directory,directory:true) { builds.append(item) }
                            return
                        }
                        // Exclude rollback contents, source/asset trees and rendered frame dumps.
                        let blocked=lower.hasPrefix("rollback") || lower.hasPrefix("previous") || lower.contains("rollback") || lower.contains(" rev") || ["frames","assets","library","intermediate","content","binaries","deriveddatacache","saved"].contains(lower)
                        guard depth>0, !blocked, ext != "app" else { return }
                        for child in children(url).prefix(2500) { collect(child,depth:depth-1,forBuilds:forBuilds) }
                    } else if v.isRegularFile == true, let item=file(url,under:directory) {
                        if forBuilds && artifactExts.contains(ext), let build=buildFile(url,under:directory) { builds.append(build) }
                        if !forBuilds && mediaEligible(ext) { media.append(item) }
                    }
                }
                for item in entries {
                    if artifactExts.contains(item.pathExtension.lowercased()) { collect(item,depth:0,forBuilds:true) }
                    if mediaEligible(item.pathExtension.lowercased()) { collect(item,depth:0,forBuilds:false) }
                }
                for name in ["builds","deliverables","dist","releases"] {
                    if let folder=known[name]?.first { collect(folder,depth:2,forBuilds:true) }
                }
                for name in ["previews","screenshots","clips","captures","deliverables"] {
                    if let folder=known[name]?.first { collect(folder,depth:2,forBuilds:false) }
                }
                let old=previous.first(where:{$0.id==directory.path})
                let git=checkGit ? gitSummary(directory) : old?.git
                let status=docs.first{$0.name.uppercased()=="STATUS.MD"}
                let summary=(old != nil && status==old?.status) ? old!.summary:snippet(status,under:directory)
                return LocalProject(root:directory, documents:docs,builds:Array(Set(builds.map(\.id))).compactMap{ id in builds.first{$0.id==id} }.sorted(by:mostRecent),
                    media:media.sorted(by:mostRecent).prefix(60).map{$0},summary:summary,git:git,registeredName:location.name)
            }
            .sorted {
                let a=$0.modified ?? .distantPast,b=$1.modified ?? .distantPast
                if a != b{return a>b}
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
    }
    static func gitSummary(_ root: URL) -> GitSummary? {
        guard FileManager.default.fileExists(atPath:root.appendingPathComponent(".git").path) else { return nil }
        let p=Process(), pipe=Pipe()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/git")
        p.arguments=["--no-optional-locks","-C",root.path,"-c","core.fsmonitor=false","-c","core.untrackedCache=false","status","--porcelain=v1","--branch","--untracked-files=normal"]
        p.environment=ProcessInfo.processInfo.environment.merging(["GIT_OPTIONAL_LOCKS":"0","GIT_TERMINAL_PROMPT":"0"]){_,b in b}
        p.standardOutput=pipe; p.standardError=FileHandle.nullDevice
        do { try p.run() } catch { return GitSummary(label:"Git unavailable",checked:Date()) }
        let d=pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus==0, let result=String(data:d,encoding:.utf8) else {return GitSummary(label:"Git status unavailable",checked:Date())}
        let lines=result.split(separator:"\n")
        let branch=lines.first.map{String($0).replacingOccurrences(of:"## ",with:"")} ?? "Git"
        let changes=lines.dropFirst().count
        return GitSummary(label:branch+" · "+(changes==0 ? "Clean" : "\(changes) listed changes"),checked:Date())
    }
}

/// The gallery uses the visible project’s media order, including supported clips.
struct MediaGallery {
    let items: [LocalFile]
    init(media: [LocalFile]) {
        var seen=Set<String>()
        items = media.filter { ProjectScanner.mediaEligible($0.url.pathExtension.lowercased()) && seen.insert($0.id).inserted }
    }
    func index(of file: LocalFile) -> Int? { items.firstIndex { $0.id == file.id } }
    func neighbour(of file: LocalFile, step: Int) -> LocalFile? {
        guard !items.isEmpty, let i=index(of:file) else {return nil}
        let offset=(step % items.count + items.count) % items.count
        return items[(i+offset)%items.count]
    }
}

/// Immutable ordering for one open viewer. Refreshes never replace this list.
struct MediaSession: Equatable {
    let items:[LocalFile]
    private(set) var index:Int
    init?(media:[LocalFile],selected:LocalFile) {
        let gallery=MediaGallery(media:media)
        guard let index=gallery.index(of:selected) else{return nil}
        self.items=gallery.items
        self.index=index
    }
    var current:LocalFile {items[index]}
    mutating func advance(_ step:Int) {
        let count=items.count
        guard count>1 else{return}
        let offset=(step % count + count) % count
        index=(index+offset)%count
    }
}

enum LocalSearchKind: String, Sendable {
    case project = "Project", document = "Document", history = "History", build = "Build", media = "Preview"
    var symbol:String {
        switch self {case .project:return "folder";case .document:return "doc.text";case .history:return "clock.arrow.circlepath";case .build:return "shippingbox";case .media:return "photo.on.rectangle"}
    }
}
struct SearchRecord: Equatable, Sendable, Identifiable {
    let projectID:String
    let projectName:String
    let title:String
    let relativePath:String
    let kind:LocalSearchKind
    let file:LocalFile?
    let updated:Date
    let normalizedTitle:String
    let normalizedHeader:String
    let text:String
    let normalizedText:String
    var id:String {kind.rawValue+":"+(file?.id ?? projectID)}
    init(project:LocalProject,title:String,kind:LocalSearchKind,file:LocalFile?=nil,text:String="") {
        projectID=project.id;projectName=project.name;self.title=title;self.kind=kind;self.file=file
        relativePath=file?.url.path.replacingOccurrences(of:project.root.path+"/",with:"") ?? project.name
        updated=file?.modified ?? project.modified ?? .distantPast
        normalizedTitle=LocalSearch.fold(title)
        normalizedHeader=LocalSearch.fold(project.name+" "+title+" "+relativePath)
        self.text=text;normalizedText=LocalSearch.fold(text)
    }
    init(metadata r:SearchRecord) {
        projectID=r.projectID;projectName=r.projectName;title=r.title;relativePath=r.relativePath
        kind=r.kind;file=r.file;updated=r.updated;normalizedTitle=r.normalizedTitle;normalizedHeader=r.normalizedHeader
        text="";normalizedText=""
    }
    func readText()->String {
        guard kind == .document || kind == .history,let file else{return ""}
        return ProjectScanner.read(file,under:URL(fileURLWithPath:projectID,isDirectory:true),limit:kind == .history ? 2_000_000:512_000) ?? ""
    }

}
struct SearchHit:Identifiable,Equatable,Sendable {
    let record:SearchRecord
    let excerpt:String
    let score:Int
    var id:String {record.id}
}
enum LocalSearch {
    static func fold(_ s:String)->String {s.folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX")).precomposedStringWithCanonicalMapping}
    static func contains(_ text:String,_ term:String)->Bool {
        (text as NSString).range(of:term,options:.literal).location != NSNotFound
    }
    static func words(_ s:String)->[String] {fold(s).split(whereSeparator:{$0.isWhitespace}).map(String.init)}
    static func excerpt(_ text:String, terms:[String])->String {
        guard !text.isEmpty else{return ""}
        var firstAny:String?,firstAll:String?
        text.enumerateLines { line,stop in
            if Task.isCancelled {stop=true;return}
            let normalized=fold(line)
            if terms.allSatisfy({contains(normalized,$0)}) {firstAll=line;stop=true}
            else if firstAny==nil && terms.contains(where:{contains(normalized,$0)}) {firstAny=line}
        }
        guard var line=(firstAll ?? firstAny)?.trimmingCharacters(in:.whitespaces),!line.isEmpty else{return ""}
        // Center long excerpts near a found term.
        if line.count>220,let first=terms.first(where:{fold(line).contains($0)}),
           let range=line.range(of:first,options:[.caseInsensitive,.diacriticInsensitive]) {
            let before=line.distance(from:line.startIndex,to:range.lowerBound)
            if before>70 {line="…"+String(line.dropFirst(before-55))}
        }
        return line.count>220 ? String(line.prefix(217))+"…" : line
    }
}

/// Find the same case/diacritic-insensitive words in the rendered document, not URLs
/// hidden by Markdown. Distinct overlapping word hits form a single highlight.
enum DocumentFind {
    struct Match:Equatable,Sendable {let line:Int;let occurrence:Int}
    static func rendered(_ line:String)->AttributedString {
        if line.hasPrefix("#") {return AttributedString(line.drop(while:{$0=="#"}).trimmingCharacters(in:.whitespaces))}
        return (try? AttributedString(markdown:line,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(line)
    }
    static func ranges(_ text:String,query:String)->[Range<String.Index>] {
        var found=[Range<String.Index>]()
        for term in Set(LocalSearch.words(query)) where !term.isEmpty {
            var cursor=text.startIndex
            while cursor<text.endIndex,let match=text.range(of:term,options:[.caseInsensitive,.diacriticInsensitive],range:cursor..<text.endIndex) {
                guard match.upperBound>cursor else{break}
                found.append(match);cursor=match.upperBound
            }
        }
        let sorted=found.sorted{$0.lowerBound==$1.lowerBound ? $0.upperBound>$1.upperBound:$0.lowerBound<$1.lowerBound}
        var merged=[Range<String.Index>]()
        for range in sorted {
            if let last=merged.last,range.lowerBound<last.upperBound {
                merged[merged.count-1]=last.lowerBound..<max(last.upperBound,range.upperBound)
            } else {merged.append(range)}
        }
        return merged
    }
    static func matches(_ lines:[String],query:String)->[Match] {
        guard !LocalSearch.words(query).isEmpty else{return []}
        var results=[Match]()
        for (i,line) in lines.enumerated() {
            if Task.isCancelled{return []}
            // Skip Markdown parsing where no source word occurs.
            guard !ranges(line,query:query).isEmpty else{continue}
            let plain=String(rendered(line).characters)
            for n in ranges(plain,query:query).indices {results.append(Match(line:i,occurrence:n))}
        }
        return results
    }
}
/// Search hits retain only metadata and a short excerpt, never document bodies.
enum SearchRanking {
    typealias Ranked=(record:SearchRecord,score:Int)
    static func score(_ r:SearchRecord,terms:[String])->Int {
        let whole=terms.joined(separator:" ")
        let direct=terms.allSatisfy{LocalSearch.contains(r.normalizedTitle,$0)}
        let header=terms.allSatisfy{LocalSearch.contains(r.normalizedHeader,$0)}
        if r.kind == .project && r.normalizedTitle==whole {return 120}
        if r.kind == .project && direct {return 110}
        if direct {return r.normalizedTitle==whole ? 100:90}
        if r.kind == .project {return 80}
        if header {return 65}
        return r.kind == .history ? 45:55
    }
    static func matches(_ r:SearchRecord,body:String,terms:[String])->Bool {
        terms.allSatisfy{LocalSearch.contains(r.normalizedHeader,$0) || LocalSearch.contains(body,$0)}
    }
    static func finish(_ ranked:[Ranked],terms:[String],limit:Int,excerpt:(SearchRecord)->String)->[SearchHit] {
        let ordered=ranked.sorted {
            if $0.score != $1.score{return $0.score>$1.score}
            if $0.record.updated != $1.record.updated{return $0.record.updated>$1.record.updated}
            let titleOrder=$0.record.title.localizedCaseInsensitiveCompare($1.record.title)
            if titleOrder != .orderedSame{return titleOrder == .orderedAscending}
            return $0.record.id<$1.record.id
        }
        var hits=[SearchHit]()
        for item in ordered.prefix(max(0,limit)) {
            if Task.isCancelled{return []}
            hits.append(SearchHit(record:SearchRecord(metadata:item.record),excerpt:excerpt(item.record),score:item.score))
        }
        return hits
    }
    static func metadata(_ projects:[LocalProject],includeHistory:Bool)->[SearchRecord] {
        projects.flatMap { project in
            [SearchRecord(project:project,title:project.name,kind:.project)] +
            project.documents.compactMap { file in
                let history=file.name.uppercased()=="HISTORY.MD"
                return history && !includeHistory ? nil:SearchRecord(project:project,title:file.name,kind:history ? .history:.document,file:file)
            } +
            project.builds.map{SearchRecord(project:project,title:$0.name,kind:.build,file:$0)} +
            project.media.map{SearchRecord(project:project,title:$0.name,kind:.media,file:$0)}
        }
    }
}
struct SearchSnapshot:Equatable,Sendable {
    var records:[SearchRecord]=[]
    func matches(_ query:String,includeHistory:Bool,limit:Int=100)->[SearchHit] {
        let terms=LocalSearch.words(query)
        guard !terms.isEmpty else{return []}
        var ranked=[SearchRanking.Ranked]()
        for r in records {
            if Task.isCancelled{return []}
            if r.kind == .history && !includeHistory {continue}
            guard SearchRanking.matches(r,body:r.normalizedText,terms:terms) else{continue}
            ranked.append((r,SearchRanking.score(r,terms:terms)))
        }
        return SearchRanking.finish(ranked,terms:terms,limit:limit) {r in
            terms.contains(where:{LocalSearch.contains(r.normalizedText,$0)}) ? LocalSearch.excerpt(r.text,terms:terms):""
        }
    }
}
struct MemorySearchIndex {
    private struct Cached {let metadata:SearchRecord;let record:SearchRecord}
    private var cache=[String:Cached]()
    private(set) var readCount=0
    mutating func refresh(_ projects:[LocalProject],includeHistory:Bool)->SearchSnapshot {
        refresh(SearchRanking.metadata(projects,includeHistory:includeHistory))
    }
    mutating func refresh(_ metadata:[SearchRecord])->SearchSnapshot {
        let known=Set(metadata.map(\.id))
        cache=cache.filter{known.contains($0.key)}
        let records=metadata.map {r in
            guard r.kind == .document || r.kind == .history else{return r}
            if let old=cache[r.id],old.metadata==r {return old.record}
            readCount+=1
            let record=r.withText(r.readText())
            cache[r.id]=Cached(metadata:r,record:record)
            return record
        }
        return SearchSnapshot(records:records)
    }
}
private extension SearchRecord {
    func withText(_ value:String)->SearchRecord {
        SearchRecord(metadata:self,body:value)
    }
    init(metadata r:SearchRecord,body:String) {
        projectID=r.projectID;projectName=r.projectName;title=r.title;relativePath=r.relativePath
        kind=r.kind;file=r.file;updated=r.updated;normalizedTitle=r.normalizedTitle;normalizedHeader=r.normalizedHeader
        text=body;normalizedText=LocalSearch.fold(body)
    }
}
/// Native SQLite temporary database. SQLite owns/deletes the private temporary
/// file, including on ordinary process exit; no persistent index or project writes.
private final class TemporarySearchDatabase {
    private let db:OpaquePointer
    private let transient=unsafeBitCast(-1,to:sqlite3_destructor_type.self)
    struct Failure:Error {}
    init()throws {
        var connection:OpaquePointer?
        guard sqlite3_open_v2("",&connection,SQLITE_OPEN_READWRITE|SQLITE_OPEN_CREATE|SQLITE_OPEN_PRIVATECACHE,nil)==SQLITE_OK,let connection else {
            if let connection {sqlite3_close(connection)}
            throw Failure()
        }
        db=connection
        do {
            try exec("PRAGMA temp_store=FILE; PRAGMA cache_size=-8192; PRAGMA journal_mode=OFF; PRAGMA synchronous=OFF; CREATE TABLE docs(id TEXT PRIMARY KEY, header TEXT NOT NULL, body TEXT NOT NULL, original TEXT NOT NULL)")
        } catch {sqlite3_close(db);throw error}
    }
    deinit {sqlite3_close(db)}
    private func exec(_ sql:String)throws {
        guard sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK else{throw Failure()}
    }
    private func statement(_ sql:String)throws->OpaquePointer {
        var stmt:OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil)==SQLITE_OK,let stmt else{throw Failure()}
        return stmt
    }
    private func bind(_ text:String,_ stmt:OpaquePointer,_ index:Int32)throws {
        guard text.withCString({sqlite3_bind_text(stmt,index,$0,Int32(text.utf8.count),transient)})==SQLITE_OK else{throw Failure()}
    }
    private func string(_ stmt:OpaquePointer,_ index:Int32)->String {
        guard let ptr=sqlite3_column_text(stmt,index) else{return ""}
        return String(decoding:UnsafeBufferPointer(start:ptr,count:Int(sqlite3_column_bytes(stmt,index))),as:UTF8.self)
    }
    func releaseMemory(){sqlite3_db_release_memory(db)}
    func update(_ old:[String:SearchRecord],_ new:[String:SearchRecord])throws {
        try exec("BEGIN")
        do {
            let delete=try statement("DELETE FROM docs WHERE id=?")
            defer{sqlite3_finalize(delete)}
            for id in old.keys where new[id]==nil {
                try bind(id,delete,1)
                guard sqlite3_step(delete)==SQLITE_DONE else{throw Failure()}
                sqlite3_reset(delete)
            }
            let write=try statement("INSERT OR REPLACE INTO docs VALUES(?,?,?,?)")
            defer{sqlite3_finalize(write)}
            for (id,r) in new where old[id] != r {
                try autoreleasepool {
                    let body=r.readText()
                    try bind(id,write,1);try bind(r.normalizedHeader,write,2);try bind(LocalSearch.fold(body),write,3);try bind(body,write,4)
                    guard sqlite3_step(write)==SQLITE_DONE else{throw Failure()}
                    sqlite3_reset(write);sqlite3_clear_bindings(write)
                }
            }
            try exec("COMMIT")
        } catch {try? exec("ROLLBACK");throw error}
    }
    func matches(_ metadata:[SearchRecord],terms:[String],includeHistory:Bool,limit:Int)throws->[SearchHit] {
        // Exact literal substrings, not FTS word semantics or LIKE wildcards.
        // Bound SQL size on unusually long queries and verify remaining terms.
        let leading=Array(terms.prefix(48))
        let sql="SELECT id"+(terms.count>leading.count ? ",body":"")+" FROM docs WHERE "+leading.map{_ in "(instr(header,?)>0 OR instr(body,?)>0)"}.joined(separator:" AND ")
        let stmt=try statement(sql)
        defer{sqlite3_finalize(stmt)}
        for (i,t) in leading.enumerated(){try bind(t,stmt,Int32(i*2+1));try bind(t,stmt,Int32(i*2+2))}
        let map=Dictionary(uniqueKeysWithValues:metadata.map{($0.id,$0)})
        var ranked=[SearchRanking.Ranked]()
        while true {
            if Task.isCancelled{return []}
            let result=sqlite3_step(stmt)
            if result==SQLITE_DONE {break}
            guard result==SQLITE_ROW else{throw Failure()}
            guard let r=map[string(stmt,0)],includeHistory || r.kind != .history else{continue}
            if terms.count>leading.count && !SearchRanking.matches(r,body:string(stmt,1),terms:terms){continue}
            ranked.append((r,SearchRanking.score(r,terms:terms)))
        }
        let read=try statement("SELECT original FROM docs WHERE id=?")
        defer{sqlite3_finalize(read)}
        var failed=false
        let hits=SearchRanking.finish(ranked,terms:terms,limit:limit){r in
            if r.kind != .document && r.kind != .history {return ""}
            do {
                try bind(r.id,read,1)
                defer{sqlite3_reset(read);sqlite3_clear_bindings(read)}
                guard sqlite3_step(read)==SQLITE_ROW else{throw Failure()}
                return autoreleasepool{LocalSearch.excerpt(string(read,0),terms:terms)}
            } catch {failed=true;return ""}
        }
        if failed {throw Failure()}
        return hits
    }
}
/// Size refers to eligible source text, not process RSS. Hysteresis avoids
/// switching repeatedly as a corpus grows/shrinks around the threshold.
struct AdaptiveSearchIndex {
    enum Mode:String {case memory,disk,streaming}
    private(set) var mode:Mode = .memory
    private(set) var revision=0
    private var metadata=[SearchRecord]()
    private var memory=MemorySearchIndex()
    private var snapshot=SearchSnapshot()
    private var disk:TemporarySearchDatabase?
    private let high:Int,low:Int
    private let allowDisk:Bool
    init(high:Int=32*1024*1024,low:Int=24*1024*1024,allowDisk:Bool=true){
        self.high=high;self.low=low;self.allowDisk=allowDisk
    }
    mutating func refresh(_ projects:[LocalProject],includeHistory:Bool,pressure:Bool=false)->Int {
        let next=SearchRanking.metadata(projects,includeHistory:includeHistory)
        let bytes=next.reduce(0){sum,r in
            guard r.kind == .document || r.kind == .history,let file=r.file,file.bytes <= (r.kind == .history ? 2_000_000:512_000) else{return sum}
            return sum+max(0,file.bytes)
        }
        let wantsDisk=pressure || bytes >= (mode == .memory ? high:low)
        if next==metadata && (wantsDisk == (mode != .memory)) {
            if pressure {disk?.releaseMemory()}
            return revision
        }
        let previous=metadata
        metadata=next;revision+=1
        if wantsDisk {
            // Drop both references before building the disk index.
            memory=MemorySearchIndex();snapshot=SearchSnapshot()
            do {
                guard allowDisk else{throw TemporarySearchDatabase.Failure()}
                let old=disk == nil ? [:]:Dictionary(uniqueKeysWithValues:previous.map{($0.id,$0)})
                if disk==nil {disk=try TemporarySearchDatabase()}
                try disk!.update(old,Dictionary(uniqueKeysWithValues:next.map{($0.id,$0)}))
                mode = .disk
                if pressure {disk?.releaseMemory()}
            } catch {disk=nil;mode = .streaming}
        } else {
            disk=nil;mode = .memory;snapshot=memory.refresh(next)
        }
        return revision
    }
    mutating func matches(_ query:String,includeHistory:Bool,limit:Int=100)->[SearchHit] {
        let terms=LocalSearch.words(query)
        guard !terms.isEmpty else{return []}
        if mode == .memory {return snapshot.matches(query,includeHistory:includeHistory,limit:limit)}
        if let disk {
            do {return try disk.matches(metadata,terms:terms,includeHistory:includeHistory,limit:limit)}
            catch {self.disk=nil;mode = .streaming}
        }
        // Low-memory fallback: read one recognised document at a time, never
        // silently discard results or allocate the entire corpus after disk failure.
        var ranked=[SearchRanking.Ranked]()
        for r in metadata {
            if Task.isCancelled{return []}
            if r.kind == .history && !includeHistory {continue}
            let matched=autoreleasepool{SearchRanking.matches(r,body:LocalSearch.fold(r.readText()),terms:terms)}
            if matched {ranked.append((r,SearchRanking.score(r,terms:terms)))}
        }
        return SearchRanking.finish(ranked,terms:terms,limit:limit){r in
            autoreleasepool{LocalSearch.excerpt(r.readText(),terms:terms)}
        }
    }
}
actor SearchIndexService {
    private var index=AdaptiveSearchIndex()
    func refresh(_ projects:[LocalProject],includeHistory:Bool,pressure:Bool)->Int? {
        guard !Task.isCancelled else{return nil}
        return index.refresh(projects,includeHistory:includeHistory,pressure:pressure)
    }
    func matches(_ query:String,includeHistory:Bool)->[SearchHit] {
        guard !Task.isCancelled else{return []}
        return index.matches(query,includeHistory:includeHistory)
    }
}

/// Filters the recursive stream to data the passive UI actually reads.
enum RelevantProjectChange {
    static func matches(root:URL,path:String)->Bool {
        func normal(_ path:String)->String {
            let clean=(path as NSString).standardizingPath
            if clean.hasPrefix("/private/var/") || clean.hasPrefix("/private/tmp/") {return String(clean.dropFirst(8))}
            return clean
        }
        let base=normal(root.path)
        let clean=normal(path)
        if clean==base {return true}
        guard clean.hasPrefix(base+"/") else{return false}
        let parts=clean.dropFirst(base.count+1).split(separator:"/").map{String($0).lowercased()}
        guard !parts.isEmpty else{return false}
        if parts.count>=3,parts[1]==".git" {
            return ["head","index","packed-refs","refs"].contains(parts[2]) && !parts.last!.hasSuffix(".lock")
        }
        guard !parts.contains(where:{$0.hasPrefix(".")}) else{return false}
        if parts.count==1 {return true} // Added, removed or renamed project.
        let standard:Set<String>=["builds","deliverables","dist","releases","previews","screenshots","clips","captures"]
        if parts.count==2 {
            let item=parts[1]
            return standard.contains(item) || ProjectScanner.documentNames.contains(where:{$0.lowercased()==item}) ||
                ProjectScanner.mediaEligible(URL(fileURLWithPath:item).pathExtension) || ProjectScanner.artifactExts.contains(URL(fileURLWithPath:item).pathExtension)
        }
        let folder=parts[1]
        if parts[1].hasSuffix(".app") {return true}
        guard standard.contains(folder) else{return false}
        if parts.dropFirst(2).contains(where:{$0.contains("rollback") || $0.hasPrefix("previous") || $0.contains(" rev") || ["frames","assets","library","content","binaries","intermediate","saved","deriveddatacache"].contains($0)}) {return false}
        if parts.dropFirst(2).contains(where:{$0.hasSuffix(".app")}) {return true}
        // Immediate and nested artifact folder additions/removals and actual preview files.
        return parts.count<=4 || (parts.count==5 && ProjectScanner.mediaEligible(URL(fileURLWithPath:clean).pathExtension))
    }
}
/// macOS emits local file notifications only while this app is running.
final class ProjectChangeWatcher {
    private let root:URL
    private let changed:()->Void
    private let exactProject:Bool
    private var stream:FSEventStreamRef?
    init(root:URL,exactProject:Bool=false,changed:@escaping ()->Void){self.root=root;self.exactProject=exactProject;self.changed=changed}
    func start()->Bool {
        guard stream==nil else{return true}
        var context=FSEventStreamContext(version:0,info:Unmanaged.passUnretained(self).toOpaque(),retain:nil,release:nil,copyDescription:nil)
        let opts=FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        guard let s=FSEventStreamCreate(kCFAllocatorDefault,{ _,info,count,paths,flags,_ in
            guard let info else{return}
            let watcher=Unmanaged<ProjectChangeWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths=Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as NSArray
            let rescan=FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged)
            for i in 0..<count {
                if flags[i] & rescan != 0 || ((paths[i] as? String).map{RelevantProjectChange.matches(root:watcher.exactProject ? watcher.root.deletingLastPathComponent():watcher.root,path:$0)} ?? false) {
                    watcher.changed();break
                }
            }
        },&context,[root.path] as CFArray,FSEventStreamEventId(kFSEventStreamEventIdSinceNow),0.25,opts) else{return false}
        FSEventStreamSetDispatchQueue(s,DispatchQueue.main)
        guard FSEventStreamStart(s) else {FSEventStreamInvalidate(s);FSEventStreamRelease(s);return false}
        stream=s
        return true
    }
    func stop(){
        guard let stream else{return}
        FSEventStreamStop(stream);FSEventStreamInvalidate(stream);FSEventStreamRelease(stream);self.stream=nil
    }
    deinit{stop()}
}
