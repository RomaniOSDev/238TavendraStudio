import UIKit
import SwiftUI
import AppTrackingTransparency
import AdjustSdk

@main
class AppDelegate: UIResponder, UIApplicationDelegate {
    
    static var orientationLock: UIInterfaceOrientationMask = .all
    static let crimsonLatticeBloomfield = "crimsonLatticeBloomfield"
    private var tarnishedEmberChoirs = false
    
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        AppDelegate.orientationLock
    }
    
    func application(_ application: UIApplication,didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        
        PushManager.shared.start()
        
        UserDefaults.standard.set(
            ATTrackingManager.trackingAuthorizationStatus != .notDetermined,
            forKey: Self.crimsonLatticeBloomfield)
        
        if let config = ADJConfig(appToken: "84nu0bfbwrk0", environment: ADJEnvironmentProduction) {
            config.logLevel = .verbose
            config.attConsentWaitingInterval = 20
            Adjust.initSdk(config)
        }
        
        return true
    }
    
    func application(_ application: UIApplication,didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushManager.shared.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushManager.shared.didFailToRegister(error: error)
    }

    func saggingFogVigil() {
        guard !tarnishedEmberChoirs, ATTrackingManager.trackingAuthorizationStatus == .notDetermined else { return }
        tarnishedEmberChoirs = true
        
        Task {
            defer { tarnishedEmberChoirs = false }
            try? await Task.sleep(for: .seconds(1))
            guard UIApplication.shared.applicationState == .active else { return }
            _ = await Adjust.requestAppTrackingAuthorization()
            let shimmeringAnvilTides = ATTrackingManager.trackingAuthorizationStatus != .notDetermined
            UserDefaults.standard.set(shimmeringAnvilTides, forKey: AppDelegate.crimsonLatticeBloomfield)
        }
    }
}
