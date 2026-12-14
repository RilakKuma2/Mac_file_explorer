import AppKit
import Testing
@testable import MacExplorer

@MainActor
@Suite("Control hit testing", .serialized)
struct ControlHitTestingTests {
    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews + view.subviews.flatMap(descendants)
    }

    private func buttons(_ root: NSView, _ action: String) -> [NSButton] {
        descendants(root).compactMap { $0 as? NSButton }.filter {
            !$0.isHiddenOrHasHiddenAncestor && $0.action == NSSelectorFromString(action)
        }
    }

    private func checkHit(_ control: NSView, at part: NSView? = nil) throws {
        let root = try #require(control.window?.contentView?.superview)
        let target = part ?? control
        let center = NSPoint(x: target.bounds.midX, y: target.bounds.midY)
        let point = target.convert(center, to: root.superview)
        #expect(root.hitTest(point) === control)
    }

    @Test("Resizing an asymmetric split preserves separate tab, toolbar and zoom targets")
    func shrinkSplit() throws {
        let controller = ExplorerWindowViewController(initialURL: FileManager.default.temporaryDirectory)
        let window = ExplorerWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 730),
                                    styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
                                    backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.contentViewController = controller
        defer { window.contentViewController = nil }
        func resize(_ width: CGFloat) {
            window.setContentSize(NSSize(width: width, height: 730))
            window.layoutIfNeeded()
            controller.view.layoutSubtreeIfNeeded()
        }
        resize(1200)
        controller.toggleSplitView()
        let split = try #require(descendants(controller.view).compactMap { $0 as? NSSplitView }
            .first { $0.identifier?.rawValue == "browserPaneSplit" })
        for (position, width) in [(160, 420), (1039, 680), (600, 580), (600, 400)] {
            resize(1200)
            split.setPosition(CGFloat(position), ofDividerAt: 0)
            resize(CGFloat(width))
            #expect(split.arrangedSubviews.allSatisfy { $0.frame.width >= 159.5 })
            for action in ["addTab:", "showMoreMenu:", "toggleDetailsPane:", "zoomOut:", "zoomIn:"] {
                let targets = buttons(controller.view, action)
                #expect(targets.count == 2)
                for target in targets { try checkHit(target) }
            }
        }
        resize(1200)
        #expect(descendants(split).filter { $0.identifier?.rawValue == "browserSidebar" }.count == 1)
    }

    @Test("A saved narrow sidebar keeps volume eject inside the divider")
    func narrowSidebar() throws {
        let defaults = UserDefaults.standard
        let key = "ExplorerSidebarWidth"
        let previous = defaults.object(forKey: key)
        defaults.set(80, forKey: key)
        defer { defaults.set(previous, forKey: key) }
        let browser = MainViewController(initialLocation: .home)
        let window = NSWindow(contentViewController: browser)
        defer { window.contentViewController = nil }
        let sidebar = try #require(browser.children.compactMap { $0 as? SidebarViewController }.first)
        let disk = FinderSidebarEntry(title: "External drive", url: URL(fileURLWithPath: "/Volumes/Test"),
                                      symbolName: "externaldrive", canEject: true)
        sidebar.applySidebarSnapshot(SidebarContentSnapshot(
            showsRecents: false, showsTrash: false, picturesURL: nil, trashURL: FileManager.default.temporaryDirectory,
            pinnedFolderURLs: [], favorites: [], iCloudLocations: [], locations: [disk], favoriteTags: []
        ))
        window.setContentSize(NSSize(width: 640, height: 650))
        window.layoutIfNeeded()
        let eject = try #require(buttons(sidebar.view, "ejectVolumeButton:").first)
        #expect(eject.bounds.width >= 20)
        try checkHit(eject)
    }

    @Test("Home cards include their captions and pins and the disclosure preserves collapsed state")
    func homeControls() throws {
        let home = HomeViewController()
        let delegate = HomeDelegate()
        home.delegate = delegate
        let window = NSWindow(contentViewController: home)
        defer { window.contentViewController = nil }
        for width in [820, 210, 560] {
            window.setContentSize(NSSize(width: width, height: 750))
            window.layoutIfNeeded()
            home.viewDidLayout()
            window.layoutIfNeeded()
            let cards = buttons(home.view, "openLocation:")
            #expect(cards.count == 6)
            for card in cards {
                for part in card.subviews {
                    try checkHit(card, at: part)
                }
            }
        }
        let toggle = try #require(buttons(home.view, "toggleQuickAccess:").first)
        try checkHit(toggle)
        toggle.sendAction(toggle.action, to: toggle.target)
        #expect(buttons(home.view, "openLocation:").isEmpty)
        toggle.sendAction(toggle.action, to: toggle.target)
        #expect(buttons(home.view, "openLocation:").count == 6)
        try checkHit(#require(buttons(home.view, "showFavorites:").first))
        let menu = home.favoritesMenu()
        let item = try #require(menu.items.first)
        #expect(item.title == "Example")
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(delegate.opened == delegate.homeFavorites.first?.url)
    }

    @Test("Narrow network views keep the server actions and disconnect button reachable")
    func narrowNetwork() throws {
        let network = NetworkViewController()
        let window = NSWindow(contentViewController: network)
        defer { window.contentViewController = nil }
        network.displayMountedVolumes([URL(fileURLWithPath: "/Volumes/Example very long network share name")])
        for width in [800, 210, 160, 480] {
            window.setContentSize(NSSize(width: width, height: 720))
            window.layoutIfNeeded()
            network.viewDidLayout()
            window.layoutIfNeeded()
            for action in ["connectToServer:", "browseInFinder:", "addSavedServer:", "disconnectVolume:"] {
                let target = try #require(buttons(network.view, action).first)
                #expect(target.bounds.width > 60)
                try checkHit(target)
            }
        }
    }

    @Test("Zoom commands never change a hidden file list")
    func hiddenFileList() throws {
        for location in [BrowserLocation.home, .recents, .network] {
            let browser = MainViewController(initialLocation: location)
            let window = NSWindow(contentViewController: browser)
            defer { window.contentViewController = nil }
            let list = try #require(browser.children.compactMap { $0 as? FileListViewController }.first)
            let original = list.zoomLevel
            #expect(buttons(browser.view, "zoomIn:").isEmpty)
            #expect(buttons(browser.view, "zoomOut:").isEmpty)
            browser.zoomIn(nil)
            #expect(list.zoomLevel == original)
            browser.zoomOut(nil)
            #expect(list.zoomLevel == original)
        }
    }
}

private final class HomeDelegate: HomeViewControllerDelegate {
    let homeFavorites = [(title: "Example", url: URL(fileURLWithPath: "/tmp/example"))]
    var opened: URL?

    func homeView(_ homeView: HomeViewController, didOpen url: URL) {
        opened = url
    }
}
