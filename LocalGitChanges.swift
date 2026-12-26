import Foundation
import CryptoKit
import Darwin

/// On-demand comparison of one tracked UTF-8 document. Read Git objects, not
/// worktree diff drivers or filters; compare bounded copies outside the repo.
enum LocalGitChanges {
    private static let limit = 512 * 1024
    enum Basis { case working, latestCommit }
    enum Result: Equatable, Sendable {
        case patch([String]), committed(String,[String]), emptyAddition, clean, noHistory, noTextChanges, parentUnavailable, untracked, noRepository, missing, unsupported, tooLarge, failed, noReviewSnapshot, reviewUnchanged, reviewUnavailable
        var lines: [String]? {switch self {case .patch(let lines),.committed(_,let lines):lines;default:nil}}
        var explanation: String {
            switch self {
            case .emptyAddition: "This newly tracked file is empty and does not exist in HEAD."
            case .clean: "This file matches HEAD. No working-file changes."
            case .untracked: "This file is not tracked in the Git index."
            case .noRepository: "This project folder is not a Git repository root."
            case .missing: "The working file no longer exists or cannot be opened safely."
            case .unsupported: "Changes are only shown for plain UTF-8 text files."
            case .tooLarge: "This file or its diff exceeds the preview limit."
            case .failed: "The local comparison could not be generated."
            case .noHistory: "No commit affecting this path was found in available history."
            case .noTextChanges: "The latest commit affecting this path has no text edits."
            case .noReviewSnapshot: "No previous text snapshot is available. The file may have changed before snapshots were enabled, been too large, or been evicted. Mark as seen to establish this file’s next review baseline, or choose a Git comparison if tracked."
            case .reviewUnchanged: "The reviewed and current text are identical. The file metadata may have changed."
            case .reviewUnavailable: "The current document could not be read safely for this review comparison. Try Refresh or Show document."
            case .parentUnavailable: "The previous revision is not available locally."
            case .patch,.committed: ""
            }
        }
    }
    struct Outline: Equatable {
        let additions:Int, removals:Int, hunks:[Int], truncated:Bool
        init(_ lines:[String]) {
            var plus=0, minus=0, heads=[Int]()
            for (i,line) in lines.enumerated() {
                if line.hasPrefix("@@ ") {heads.append(i)}
                else if line.hasPrefix("+") {plus+=1}
                else if line.hasPrefix("-") {minus+=1}
            }
            additions=plus;removals=minus;hunks=heads
            truncated=lines.last?.hasPrefix("Preview limited to ") == true
        }
    }
    private enum GitError: Error { case outputLimit, command, unsupported }
    private static func git(_ args: [String], at directory: URL, cap: Int = limit) throws -> (Int32, Data) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/git")
        process.currentDirectoryURL = directory
        process.arguments = ["--no-optional-locks", "--literal-pathspecs",
                             "-c","core.fsmonitor=false","-c","core.attributesFile=/dev/null"] + args
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_OPTIONAL_LOCKS"]="0"; env["GIT_TERMINAL_PROMPT"]="0"
        env["GIT_NO_LAZY_FETCH"]="1"; env["GIT_ALLOW_PROTOCOL"]=""
        env["GIT_CONFIG_NOSYSTEM"]="1"; env["GIT_CONFIG_GLOBAL"]="/dev/null"
        env["GIT_ATTR_NOSYSTEM"]="1"; env["LC_ALL"]="C"
        process.environment = env
        process.standardOutput=pipe; process.standardError=FileHandle.nullDevice; process.standardInput=FileHandle.nullDevice
        try process.run()
        var data=Data()
        defer { process.waitUntilExit() }
        while let bytes = try pipe.fileHandleForReading.read(upToCount:8192), !bytes.isEmpty {
            if data.count + bytes.count > cap {
                if process.isRunning { process.terminate() }
                try? pipe.fileHandleForReading.close()
                throw GitError.outputLimit
            }
            data.append(bytes)
        }
        return (process.terminationStatusAfterExit(),data)
    }
    static func text(_ data: Data) -> String? {
        guard !data.contains(where:{ $0 < 32 && ![9,10,13].contains($0) || $0 == 127 }) else { return nil }
        return String(data:data,encoding:.utf8)
    }
    private static func isObjectID(_ value: String) -> Bool {
        [40,64].contains(value.count) && value.utf8.allSatisfy {(48...57).contains($0) || (97...102).contains($0)}
    }
    private static func blob(at path:String, commit:String, root:URL) throws -> Data? {
        let (code, tree)=try git(["ls-tree","-z",commit,"--",path],at:root,cap:4096)
        guard code==0 else { throw GitError.command }
        if tree.isEmpty { return nil }
        guard let tab=tree.firstIndex(of:9),let fields=String(data:tree[..<tab],encoding:.utf8)?.split(separator:" "),
              fields.count==3,["100644","100755"].contains(fields[0]),fields[1]=="blob",
              isObjectID(String(fields[2])) else { throw GitError.unsupported }
        let (blobCode, bytes)=try git(["cat-file","blob",String(fields[2])],at:root)
        guard blobCode==0 else { throw GitError.command }
        guard text(bytes) != nil else { throw GitError.unsupported }
        return bytes
    }
    private static func patch(_ before:Data,_ after:Data, commit:String? = nil) throws -> Result {
        if before==after {return .noTextChanges}
        let scratch=FileManager.default.temporaryDirectory.appendingPathComponent("studio-git-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:scratch,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:scratch) }
        try before.write(to:scratch.appendingPathComponent("before"))
        try after.write(to:scratch.appendingPathComponent("after"))
        let (code,patch)=try git(["diff","--no-index","--no-ext-diff","--no-textconv","--no-color",
                                 "--no-renames","--text","--unified=3","--","before","after"],at:scratch,cap:limit*2)
        guard code==1,let rendered=text(patch) else { return .failed }
        var lines=rendered.components(separatedBy:"\n").drop(while:{!$0.hasPrefix("@@ ")})
        if lines.last=="" {lines.removeLast()}
        guard !lines.isEmpty else { return .failed }
        let rows=Array(lines.prefix(12000)) + (lines.count>12000 ? ["Preview limited to the first 12,000 lines."] : [])
        if let commit {return .committed(String(commit.prefix(10)),rows)}
        return .patch(rows)
    }
    /// A literal comparison of two already bounded, local text revisions.
    static func reviewed(_ before:Data,_ after:Data)->Result {
        guard before.count<=limit,after.count<=limit else{return .tooLarge}
        guard text(before) != nil,text(after) != nil else{return .unsupported}
        if before==after{return .reviewUnchanged}
        do {return try patch(before,after)}
        catch GitError.outputLimit{return .tooLarge}
        catch{return .failed}
    }
    private static func latest(_ relative:String, head:String, root:URL) throws -> Result {
        let (logCode, output)=try git(["log","--first-parent","--no-show-signature","--no-notes","-1","--format=%H",head,"--",relative],at:root,cap:128)
        guard logCode==0, let commit=String(data:output,encoding:.utf8)?.trimmingCharacters(in:.newlines) else {return .failed}
        if commit.isEmpty {return .noHistory}
        guard isObjectID(commit) else {return .failed}
        // Read the actual commit header: a shallow clone can hide parents in git log.
        let (commitCode, contents)=try git(["cat-file","commit",commit],at:root,cap:limit)
        guard commitCode==0 else {return .failed}
        let header=contents.split(separator:10,omittingEmptySubsequences:false).prefix(while:{!$0.isEmpty})
        let parent=header.lazy.compactMap { line -> String? in
            guard line.starts(with:"parent ".utf8) else {return nil}
            return String(data:Data(line.dropFirst(7)),encoding:.ascii) ?? ""
        }.first
        var before=Data()
        if let parent {
            guard isObjectID(parent),try git(["cat-file","-t",parent],at:root,cap:32).0==0 else {return .parentUnavailable}
            before=try blob(at:relative,commit:parent,root:root) ?? Data()
        }
        let after=try blob(at:relative,commit:commit,root:root) ?? Data()
        return try patch(before,after,commit:commit)
    }
    static func load(_ file: LocalFile, under project: URL, basis:Basis = .working) -> Result {
        let root=project.standardizedFileURL.resolvingSymlinksInPath()
        let path=file.url.standardizedFileURL.path
        guard path.hasPrefix(root.path + "/"), ProjectScanner.safe(file.url,under:root),
              let resources=try? file.url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
              resources.isRegularFile==true,
              let handle=try? FileHandle(forReadingFrom:file.url) else { return .missing }
        defer { try? handle.close() }
        let relative=String(path.dropFirst(root.path.count+1))
        guard !relative.split(separator:"/").contains(where:{$0 == ".git"}) else { return .unsupported }
        do {
            let (repoCode, repo)=try git(["rev-parse","--show-toplevel"],at:root,cap:4096)
            guard repoCode==0 else { return FileManager.default.fileExists(atPath:root.appendingPathComponent(".git").path) ? .failed : .noRepository }
            guard let top=String(data:repo,encoding:.utf8), top.hasSuffix("\n"),
                  URL(fileURLWithPath:String(top.dropLast())).standardizedFileURL.resolvingSymlinksInPath().path==root.path else { return .noRepository }
            let (tracked,_)=try git(["ls-files","--error-unmatch","-z","--",relative],at:root,cap:4096)
            guard tracked==0 else { return tracked==1 ? .untracked : .failed }
            let (headCode,headData)=try git(["rev-parse","--verify","HEAD^{commit}"],at:root,cap:128)
            var head:String?
            if headCode==0 {
                guard let commit=String(data:headData,encoding:.utf8)?.trimmingCharacters(in:.newlines),isObjectID(commit) else {return .failed}
                head=commit
            } else {
                // Unborn HEAD is valid, but a broken ref must not look like a new file.
                let (symbolCode, symbol)=try git(["symbolic-ref","-q","HEAD"],at:root,cap:1024)
                guard symbolCode==0,let ref=String(data:symbol,encoding:.utf8)?.trimmingCharacters(in:.newlines),ref.hasPrefix("refs/heads/"),
                      try git(["show-ref","--verify","--quiet",ref],at:root,cap:1024).0==1 else { return .failed }
            }
            if basis == .latestCommit {
                guard let head else {return .noHistory}
                return try latest(relative,head:head,root:root)
            }
            guard (resources.fileSize ?? 0) <= limit else { return .tooLarge }
            let work=try handle.read(upToCount:limit+1) ?? Data()
            guard work.count<=limit else { return .tooLarge }
            guard text(work) != nil else { return .unsupported }
            let before:Data? = try head.flatMap {try blob(at:relative,commit:$0,root:root)}
            if work==(before ?? Data()) {return before == nil ? .emptyAddition : .clean}
            return try patch(before ?? Data(),work)
        } catch GitError.outputLimit { return .tooLarge }
        catch GitError.unsupported { return .unsupported }
        catch { return .failed }
    }
}

private extension Process {
    func terminationStatusAfterExit() -> Int32 {
        waitUntilExit()
        return terminationStatus
    }
}

/// One local, bounded text revision per recognised current document. No Git
/// edits, network, media copies, background service or persistent RAM index.
/// All calls from the UI run on a utility task; lock serialises snapshot access.
final class ReviewSnapshotStore:@unchecked Sendable {
    static let documentLimit=512*1024
    static let storageLimit=32*1024*1024
    static let maximumEntries=512
    static var defaultDirectory:URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support",isDirectory:true)
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "StudioDashboard",isDirectory:true)
            .appendingPathComponent("ReviewSnapshots-v1",isDirectory:true)
    }
    private struct Record:Codable {
        let fingerprint:String
        let reviewed:Date
        let data:Data
    }
    private struct Item {
        let url:URL
        let bytes:Int
        let date:Date
    }
    private let directory:URL
    private let capacity:Int
    private let maxEntries:Int
    private let lock=NSLock()
    private let fm=FileManager.default
    init(directory:URL=ReviewSnapshotStore.defaultDirectory,capacity:Int=ReviewSnapshotStore.storageLimit,
         maxEntries:Int=ReviewSnapshotStore.maximumEntries) {
        self.directory=directory;self.capacity=max(0,capacity);self.maxEntries=max(0,maxEntries)
    }
    private static func relative(_ file:LocalFile,project:LocalProject)->String? {
        let root=project.root.standardizedFileURL
        guard file.url.deletingLastPathComponent().standardizedFileURL.path==root.path,
              ProjectScanner.documentNames.contains(where:{$0.caseInsensitiveCompare(file.name) == .orderedSame}),file.name.uppercased() != "HISTORY.MD",
              ProjectScanner.safe(file.url,under:root) else{return nil}
        return file.name
    }
    private func location(_ relative:String,project:LocalProject)->URL {
        let digest=SHA256.hash(data:Data((project.id+"\u{0}"+relative).utf8))
        return directory.appendingPathComponent(digest.map{String(format:"%02x",$0)}.joined()+".snapshot")
    }
    private func prepareDirectory()->Bool {
        do {
            try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let values=try directory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
            guard values.isDirectory==true,values.isSymbolicLink != true else{return false}
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:directory.path)
            return true
        }catch{return false}
    }
    private func managedItems()->[Item] {
        guard let dir=try? directory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
              dir.isDirectory==true,dir.isSymbolicLink != true else{return []}
        let urls=(try? fm.contentsOfDirectory(at:directory,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey],options:[.skipsHiddenFiles])) ?? []
        return urls.compactMap{u in
            let stem=u.deletingPathExtension().lastPathComponent
            guard u.pathExtension=="snapshot",stem.count==64,stem.utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}),
                  let v=try? u.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.contentModificationDateKey]),
                  v.isRegularFile==true,v.isSymbolicLink != true,let bytes=v.fileSize else{return nil}
            return Item(url:u,bytes:bytes,date:v.contentModificationDate ?? .distantPast)
        }.sorted{($0.date,$0.url.path)<($1.date,$1.url.path)}
    }
    private func readRecord(_ url:URL)->Record? {
        guard let dir=try? directory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
              dir.isDirectory==true,dir.isSymbolicLink != true,
              let v=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
              v.isRegularFile==true,v.isSymbolicLink != true,
              (v.fileSize ?? Int.max)<=Self.documentLimit+4096 else{return nil}
        let fd=open(url.path,O_RDONLY|O_NOFOLLOW)
        guard fd>=0 else{return nil}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer{try? handle.close()}
        guard let bytes=try? handle.read(upToCount:Self.documentLimit+4097),
              bytes.count<=Self.documentLimit+4096,
              let record=try? PropertyListDecoder().decode(Record.self,from:bytes),
              record.data.count<=Self.documentLimit,LocalGitChanges.text(record.data) != nil else{return nil}
        return record
    }
    private func currentMetadata(_ file:LocalFile,project:LocalProject)->LocalFile? {
        ProjectScanner.file(URL(fileURLWithPath:file.id),under:project.root.standardizedFileURL)
    }
    private func readCurrent(_ file:LocalFile,project:LocalProject,expected:String?=nil)->Data? {
        guard Self.relative(file,project:project) != nil,
              let before=currentMetadata(file,project:project),before.bytes<=Self.documentLimit,
              expected==nil || ProjectVisit.fingerprint(before)==expected else{return nil}
        let fd=open(file.id,O_RDONLY|O_NOFOLLOW)
        guard fd>=0 else{return nil}
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer{try? handle.close()}
        guard let data=try? handle.read(upToCount:Self.documentLimit+1) ?? Data(),
              data.count<=Self.documentLimit,data.count==before.bytes,LocalGitChanges.text(data) != nil,
              let after=currentMetadata(file,project:project),
              ProjectVisit.fingerprint(after)==ProjectVisit.fingerprint(before) else{return nil}
        return data
    }
    private func write(_ record:Record,to url:URL)->Bool {
        let encoder=PropertyListEncoder();encoder.outputFormat = .binary
        guard let data=try? encoder.encode(record),data.count<=capacity,maxEntries>0,prepareDirectory() else{return false}
        var items=managedItems().filter{$0.url.path != url.path}
        var total=items.reduce(0){$0+$1.bytes}
        while !items.isEmpty && (total+data.count>capacity || items.count+1>maxEntries) {
            let oldest=items.removeFirst()
            do{try fm.removeItem(at:oldest.url);total-=oldest.bytes}catch{return false}
        }
        guard total+data.count<=capacity,items.count+1<=maxEntries else{return false}
        do {
            // Same-directory atomic replacement. The enclosing directory is 0700.
            try data.write(to:url,options:.atomic)
            try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
            return true
        }catch{return false}
    }
    /// Preserve exact prior review metadata. During the one-time migration, only
    /// unchanged files can be seeded; never backdate a newly modified file.
    @discardableResult func capture(_ project:LocalProject,visit:ProjectVisit,only fileID:String?=nil)->Int {
        lock.lock();defer{lock.unlock()}
        var saved=0
        for file in project.documents {
            guard fileID==nil || file.id==fileID,
                  let relative=Self.relative(file,project:project),let expected=visit.files[ProjectVisit.key(file,in:project)],
                  let reviewed=visit.reviewedAt(file,in:project) else{continue}
            let url=location(relative,project:project)
            if let old=readRecord(url) {
                if old.fingerprint==expected {saved+=1;continue}
                if old.reviewed>reviewed {continue}
            }
            guard let bytes=readCurrent(file,project:project,expected:expected) else{continue}
            if write(Record(fingerprint:expected,reviewed:reviewed,data:bytes),to:url){saved+=1}
        }
        return saved
    }
    func compare(_ file:LocalFile,project:LocalProject,visit:ProjectVisit?)->LocalGitChanges.Result {
        guard let relative=Self.relative(file,project:project),let expected=visit?.files[ProjectVisit.key(file,in:project)] else{return .noReviewSnapshot}
        lock.lock()
        let record=readRecord(location(relative,project:project))
        lock.unlock()
        guard let record,record.fingerprint==expected else{return .noReviewSnapshot}
        guard let after=readCurrent(file,project:project) else{return .reviewUnavailable}
        return LocalGitChanges.reviewed(record.data,after)
    }
    /// Used only for explicit privacy cleanup; leave badge metadata untouched.
    func clear() {
        lock.lock();defer{lock.unlock()}
        for item in managedItems(){try? fm.removeItem(at:item.url)}
    }
}
