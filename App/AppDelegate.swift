import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: "Receiver", sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        CrashReporter.shared.install()
        if let crash = CrashReporter.shared.takePrevious() {
            LogUploader.shared.append("===== 上次启动的崩溃记录 =====")
            for line in crash.split(separator: "\n") { LogUploader.shared.append(String(line)) }
        }
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        let navigation = UINavigationController(rootViewController: ReceiverViewController())
        let appearance = UINavigationBarAppearance()
        appearance.configureWithDefaultBackground()
        appearance.titleTextAttributes = [.foregroundColor: UIColor.label]
        navigation.navigationBar.standardAppearance = appearance
        navigation.navigationBar.scrollEdgeAppearance = appearance
        navigation.navigationBar.tintColor = .systemBlue
        window.rootViewController = navigation
        window.makeKeyAndVisible()
        self.window = window
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        LogUploader.shared.appendStamped("场景：App 回到前台")
    }

    func sceneWillResignActive(_ scene: UIScene) {
        LogUploader.shared.appendStamped("场景：App 失去焦点（即将进入后台）")
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        LogUploader.shared.appendStamped("场景：App 已进入后台")
    }
}
