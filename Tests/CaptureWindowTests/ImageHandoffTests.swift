import AppKit
import Testing
import WebKit
@testable import CaptureShieldLab

/// The page renders the selected File. Native ImageIO checks the File behind each thumbnail. The red channel is
/// unique per crop; equal dimensions or a fresh filename cannot satisfy it.
@MainActor @Suite(.serialized) struct ImageHandoffTests {
    static let html = """
    <form id="composer"><div id="prompt-textarea" contenteditable="true">Keep draft</div>
    <button type="button" id="composer-plus-btn" aria-controls="menu">+</button>
    <input type="file" accept="image/png" id="file">
    <button type="button" data-testid="send-button">Send</button><span id="cards"></span></form>
    <div id="menu" hidden><button type="button" role="menuitem">Add photos &amp; files</button></div>
    <script>
    window.received=[];window.receivedFiles=[];window.sent=[];window.sources=new Map();window.opens=0;window.delay=20;
    const form=document.querySelector('form'), input=document.querySelector('#file'), menu=document.querySelector('#menu'),
          send=document.querySelector('[data-testid="send-button"]');
    document.querySelector('#composer-plus-btn').onclick=()=>{opens++;setTimeout(()=>menu.hidden=false,10)};
    menu.firstElementChild.onclick=()=>{menu.hidden=true;input.click()};
    send.onclick=()=>{if(!send.disabled)sent.push([...document.querySelectorAll('#cards img')].filter(i=>i.complete&&i.naturalWidth>0).map(i=>sources.get(i.src)))};
    document.querySelector('[contenteditable]').onkeydown=e=>{if(e.key==='Enter'&&!e.isComposing&&!e.shiftKey){e.preventDefault();send.click()}};
    input.onchange=()=>{
      const file=input.files[0], change=Date.now(); window.fixtureFile=file;input.value=''; const card=document.createElement('span');
      const img=new Image(), remove=document.createElement('button');remove.type='button';remove.setAttribute('aria-label','Remove file');
      remove.onclick=()=>card.remove();img.alt=file.name;img.width=22;img.height=15;
      card.setAttribute('aria-busy','true');send.disabled=true;card.append(img,remove);document.querySelector('#cards').append(card);
      const url=URL.createObjectURL(file);sources.set(url,file);
      img.onload=()=>{
        const row={change,thumbnail:Date.now(),ready:0};received.push(row);receivedFiles.push(sources.get(img.src));
        URL.revokeObjectURL(url);
        setTimeout(()=>{card.removeAttribute('aria-busy');send.disabled=false;row.ready=Date.now()},window.delay);
      };
      img.src=url;
    };
    </script>
    """
    private func fixture() async throws -> ChatWindow {
        _ = NSApplication.shared
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        let owner = ChatWindow(configuration: config, isMain: false, preferences: .init(mode: .normal), preview: true)
        owner.window?.orderFront(nil)
        owner.webView.loadHTMLString(Self.html, baseURL: nil)
        try await until(owner) { (try? await owner.webView.evaluateJavaScript("Array.isArray(window.received)")) as? Bool == true }
        return owner
    }
    private func until(_ owner: ChatWindow, line: Int = #line, _ condition: () async throws -> Bool) async throws {
        let limit = ContinuousClock.now.advanced(by: .seconds(5))
        while !(try await condition()) {
            guard .now < limit else {
                let state = try? await owner.webView.evaluateJavaScript("""
                    JSON.stringify({fileChange:!!window.fixtureFile, thumbnails:window.received?.length,
                      images:[...document.querySelectorAll('#cards img')].map(i=>[i.complete,i.naturalWidth]),
                      sendEnabled:document.querySelector('[data-testid="send-button"]')?.disabled===false})
                    """) as? String
                throw ImageInputError.message("Synthetic handoff at line \(line) timed out in \(owner.images.phase): \(state ?? "unknown")")
            }
            try await Task.sleep(for: .milliseconds(4))
        }
    }
    private func pixels(_ mark: Int) throws -> CGImage {
        let c = try #require(CGContext(data: nil, width: 1600, height: 900, bitsPerComponent: 8, bytesPerRow: 6400,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        c.setFillColor(red: CGFloat(mark)/255, green: 0, blue: 0, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
        return try #require(c.makeImage())
    }
    private func add(_ image: CGImage, to owner: ChatWindow) throws {
        owner.images.prepare(image)
        let preview = try #require(owner.window?.contentView?.subviews.compactMap { $0 as? ImagePreview }.last)
        preview.addImage()
    }
    private func markers(_ owner: ChatWindow, files: String) async throws -> [Int] {
        // Read the bytes that generated the displayed image URLs. Headless WebKit can
        // restrict pixel readback on an opaque-origin page independently of file uploads.
        let encoded = try #require(try await owner.webView.callAsyncJavaScript("""
            const files=\(files);return await Promise.all(files.map(file=>new Promise((ok,fail)=>{
                const r=new FileReader();r.onload=()=>ok(r.result.split(',')[1]);r.onerror=fail;r.readAsDataURL(file)
            })));
            """, arguments: [:], in: nil, contentWorld: .page) as? [String])
        return try encoded.map { base64 in
            let file = try ImagePreparation.decode(try #require(Data(base64Encoded: base64)))
            let pixel = try #require(file.cropping(to: CGRect(x: 800, y: 450, width: 1, height: 1)))
            let c = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return Int(try #require(c.data).load(as: UInt8.self))
        }
    }
    @Test func measureConfirmedCropHandoff() async throws {
        let owner = try await fixture(); defer { owner.images.close(); owner.closeTestFixture() }
        var handoff = [Double](), thumbnail = [Double](), webReady = [Double](), ready = [Double]()
        for i in 0..<30 {
            let mark = 40 + i * 5
            owner.images.prepare(try pixels(mark))
            let preview = try #require(owner.window?.contentView?.subviews.compactMap { $0 as? ImagePreview }.last)
            try await Task.sleep(for: .milliseconds(30)) // time spent inspecting the crop
            let start = Date().timeIntervalSince1970 * 1000
            preview.addImage()
            try await until(owner) { owner.images.phase == .visible }
            let nativeReady = Date().timeIntervalSince1970 * 1000
            let row = try #require(try await owner.webView.evaluateJavaScript("received.at(-1)") as? [String:Double])
            #expect(try await markers(owner, files: "[window.fixtureFile,receivedFiles.at(-1)]") == [mark,mark])
            handoff.append(try #require(row["change"]) - start)
            thumbnail.append(try #require(row["thumbnail"]) - start)
            webReady.append(try #require(row["ready"]) - start)
            ready.append(nativeReady - start)
            _ = try await owner.webView.evaluateJavaScript("document.querySelector('#cards').replaceChildren();true")
        }
        for (label, values) in [("file-change",handoff),("thumbnail",thumbnail),("web-ready",webReady),("native-ready",ready)] {
            let sorted = values.sorted()
            print("ImageHandoff 1600x900 n=30 \(label) p50=\(Int(sorted[14].rounded()))ms p95=\(Int(sorted[28].rounded()))ms")
        }
        #expect(try await owner.webView.evaluateJavaScript("sent.length") as? Int == 0)
    }
    @Test func nextCropWaitsWithoutReplacingAcceptedPixels() async throws {
        let owner = try await fixture(); defer { owner.images.close(); owner.closeTestFixture() }
        _ = try await owner.webView.evaluateJavaScript("window.delay=180;true")
        for n in 0..<20 {
            let a = 16 + n * 3, b = a+1, c = a+2
            try add(pixels(a), to: owner)
            if !n.isMultiple(of: 2) { try await until(owner) { owner.images.phase == .handedToPage } }
            try add(pixels(b), to: owner)
            try await until(owner) { owner.images.phase == .visible }
            try add(pixels(c), to: owner)
            try await until(owner) { owner.images.phase == .visible }
            _ = try await owner.webView.evaluateJavaScript("document.querySelector('[data-testid=send-button]').click();true")
            #expect(try await markers(owner, files: "sent.at(-1)") == [a,b,c])
            _ = try await owner.webView.evaluateJavaScript("document.querySelector('#cards').replaceChildren();true")
        }
    }
    @Test func removalWhileUploadingKeepsTheNewCrop() async throws {
        let owner = try await fixture(); defer { owner.images.close(); owner.closeTestFixture() }
        _ = try await owner.webView.evaluateJavaScript("window.delay=1200;true")
        try add(pixels(30), to: owner)
        try await until(owner) { try await owner.webView.evaluateJavaScript("received.length===1") as? Bool == true }
        let newer = try pixels(90)
        owner.images.prepare(newer)
        _ = try await owner.webView.evaluateJavaScript("document.querySelector('[aria-label=\"Remove file\"]').click();true")
        try await until(owner) { owner.images.phase == .idle }
        #expect(owner.images.isPreviewPresented && owner.images.image === newer)
        #expect(try await owner.webView.evaluateJavaScript("sent.length") as? Int == 0)
    }
    @Test func sentDraftDoesNotInheritQueuedImageOrResurrectPreview() async throws {
        let owner = try await fixture(); defer { owner.images.close(); owner.closeTestFixture() }
        _ = try await owner.webView.evaluateJavaScript("window.delay=1500;true")
        try add(pixels(45), to: owner)
        try await until(owner) { try await owner.webView.evaluateJavaScript("received.length===1") as? Bool == true }
        try add(pixels(70), to: owner)
        // The website accepts a manual send before native readiness arrives.
        _ = try await owner.webView.evaluateJavaScript("""
            const submit=document.querySelector('[data-testid="send-button"]');
            submit.disabled=false;submit.click();document.querySelector('#cards').replaceChildren();true
            """)
        try await until(owner) { owner.images.phase == .needsReview }
        owner.window?.orderOut(nil); owner.present()
        #expect(!owner.images.isPreviewPresented)
        #expect(try await owner.webView.evaluateJavaScript("sent.length") as? Int == 1)
        #expect(try await markers(owner, files: "sent[0]") == [45])
        #expect(try await owner.webView.evaluateJavaScript("received.length") as? Int == 1)
        owner.images.showPreview()
        let review = try #require(owner.window?.contentView?.subviews.compactMap { $0 as? ImagePreview }.last)
        review.addImage()
        try await until(owner) { owner.images.phase == .visible }
        #expect(try await markers(owner, files: "receivedFiles") == [45,70])
    }
    @Test func lateChooserCannotConsumeTheReplacementCrop() async throws {
        let owner = try await fixture(); defer { owner.images.close(); owner.closeTestFixture() }
        _ = try await owner.webView.evaluateJavaScript("input.addEventListener('click', e=>e.preventDefault(), {once:true});true")
        try add(pixels(55), to: owner)
        let world = ChatPageAdapter.world
        try await until(owner) { try await owner.webView.evaluateJavaScript("!!window.captureShieldOutstandingPicker", in:nil, contentWorld:world) as? Bool == true }
        let old = try #require(owner.images.chooserID)
        let doc = try #require(await AttachmentPageBridge.context(in: owner.webView, preview: true))
        owner.images.showPreview() // Withdraw A while WebKit's old callback is outstanding.
        try add(pixels(95), to: owner)
        try await until(owner) { owner.images.phase == .failed }
        #expect(await AttachmentPageBridge.claim(in: owner.webView, id: old, document: doc, filename: "image-\(old).png") == false)
        #expect(try await owner.webView.evaluateJavaScript("received.length") as? Int == 0)
        owner.images.showPreview()
        let preview = try #require(owner.window?.contentView?.subviews.compactMap { $0 as? ImagePreview }.last)
        preview.addImage()
        try await until(owner) { owner.images.phase == .visible }
        #expect(try await markers(owner, files: "receivedFiles") == [95])
    }
    @Test func navigationRevokesBothConfirmedImages() async throws {
        let owner = try await fixture(); defer { owner.images.close(); owner.closeTestFixture() }
        _ = try await owner.webView.evaluateJavaScript("window.delay=1000;true")
        try add(pixels(30), to: owner)
        try await until(owner) { owner.images.phase == .handedToPage }
        try add(pixels(90), to: owner)
        owner.webView.loadHTMLString(Self.html.replacingOccurrences(of: "Keep draft", with: "New draft"), baseURL: nil)
        try await until(owner) { try await owner.webView.evaluateJavaScript("document.querySelector('[contenteditable]')?.textContent==='New draft'") as? Bool == true }
        #expect(owner.images.phase == .idle && owner.images.image == nil)
        #expect(try await owner.webView.evaluateJavaScript("[received.length,sent.length]") as? [Int] == [0,0])
    }
}
