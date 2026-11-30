import Foundation
import InktrayCore

var completed = 0
func check(_ condition: @autoclosure () -> Bool, _ name: String) {
    guard condition() else { fputs("FAIL: \(name)\n", stderr); exit(1) }
    completed += 1; print("PASS: \(name)")
}
func rejects(_ input: String, localOnly: Bool) -> Bool {
    do { _ = try EndpointPolicy.normalizedBase(input, localOnly: localOnly); return false } catch { return true }
}
check(CaptureGeometry.pixelRect(CGRect(x:-5,y:10.25,width:60,height:100),viewSize:CGSize(width:100,height:100),imageSize:CGSize(width:200,height:200)) == CGRect(x:0,y:20,width:110,height:180), "Retina clipping")
check(CaptureGeometry.pixelRect(CGRect(x:80,y:60,width:-60,height:-40),viewSize:CGSize(width:100,height:100),imageSize:CGSize(width:200,height:300)) == CGRect(x:40,y:60,width:120,height:120), "Reversed drag and nonuniform scale")
check(CaptureGeometry.pixelRect(CGRect(x:110,y:0,width:10,height:10),viewSize:CGSize(width:100,height:100),imageSize:CGSize(width:200,height:200)) == nil, "Out-of-bounds selection")
check(CaptureGeometry.pixelRect(.zero,viewSize:.zero,imageSize:.zero) == nil, "Empty geometry")
// Window rectangles: primary 1440×900 at the origin, plus displays to the right (lower), left and above.
check(CaptureGeometry.viewRect(ofGlobalWindow:CGRect(x:100,y:50,width:400,height:300),screenFrame:CGRect(x:0,y:0,width:1440,height:900),primaryHeight:900) == CGRect(x:100,y:50,width:400,height:300), "Primary window rect")
check(CaptureGeometry.viewRect(ofGlobalWindow:CGRect(x:1540,y:400,width:200,height:100),screenFrame:CGRect(x:1440,y:-180,width:1920,height:1080),primaryHeight:900) == CGRect(x:100,y:400,width:200,height:100), "Right display aligned top")
check(CaptureGeometry.viewRect(ofGlobalWindow:CGRect(x:-1000,y:-50,width:300,height:200),screenFrame:CGRect(x:-1280,y:100,width:1280,height:800),primaryHeight:900) == CGRect(x:280,y:-50,width:300,height:200), "Left display lower")
check(CaptureGeometry.viewRect(ofGlobalWindow:CGRect(x:200,y:-1000,width:300,height:200),screenFrame:CGRect(x:0,y:900,width:1728,height:1117),primaryHeight:900) == CGRect(x:200,y:117,width:300,height:200), "Display above primary")
check(CaptureGeometry.frontmostIndex(at:CGPoint(x:50,y:50),in:[CGRect(x:40,y:40,width:20,height:20),CGRect(x:0,y:0,width:100,height:100)]) == 0, "Front window wins")
check(CaptureGeometry.frontmostIndex(at:CGPoint(x:90,y:90),in:[CGRect(x:40,y:40,width:20,height:20),CGRect(x:0,y:0,width:100,height:100)]) == 1, "Back window behind gap")
check(CaptureGeometry.frontmostIndex(at:CGPoint(x:150,y:90),in:[CGRect(x:0,y:0,width:100,height:100)]) == nil, "Desktop has no window")
let original = "你好👨‍👩‍👧‍👦\nhttps://example.com/a?x=1\nlet x = 42"
let chunks = TextChunks.split(original,limit:7)
check(chunks.joined() == original && chunks.allSatisfy { $0.count <= 7 }, "Unicode-safe lossless chunks")
check(TextChunks.split("one two three four",limit:12).first == "one two ", "Prefer word boundaries")
check(!rejects("http://127.0.0.1:1234/v1",localOnly:true), "Local LM Studio URL")
check(!rejects("https://example.com/v1",localOnly:false), "Explicit remote HTTPS")
check(rejects("https://example.com/v1",localOnly:true), "Local-only remote rejection")
check(rejects("http://192.168.1.5/v1",localOnly:false), "Remote cleartext rejection")
check(rejects("https://user:secret@example.com",localOnly:false), "URL credential rejection")
do { try await runAppUpdateChecks() }
catch { check(false, "Update check failed: \(error.localizedDescription)") }
print("\(completed) core checks passed")
