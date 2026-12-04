import Foundation
import HealthKit
import SwiftUI
import UIKit
import WebKit

@main
struct FitnessApp: App {
    var body: some Scene {
        WindowGroup {
            FitnessWebView()
                .background(Color(red: 0.067, green: 0.071, blue: 0.078).ignoresSafeArea())
                .preferredColorScheme(.dark)
        }
    }
}

private struct FitnessWebView: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let controller = config.userContentController
        controller.add(context.coordinator, name: "fitnessStorage")
        controller.add(context.coordinator, name: "fitnessHealth")
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = UIColor(red: 0.067, green: 0.071, blue: 0.078, alpha: 1)
        view.navigationDelegate = context.coordinator
        context.coordinator.attach(view)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        let controller = uiView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: "fitnessStorage")
        controller.removeScriptMessageHandler(forName: "fitnessHealth")
        coordinator.detach()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        private let health = HKHealthStore()
        private let defaults = UserDefaults.standard
        private let storageKey = "fitness.webStorage"
        private let connectedKey = "fitness.healthConnected"
        private let pageURL = Bundle.main.url(forResource: "index", withExtension: "html")
        private weak var view: WKWebView?
        private var observers: [NSObjectProtocol] = []
        private var isReady = false
        private var isSyncing = false

        func attach(_ view: WKWebView) {
            self.view = view
            let center = NotificationCenter.default
            for event in [UIApplication.didBecomeActiveNotification, UIApplication.significantTimeChangeNotification] {
                observers.append(center.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                    self?.refreshIfConnected()
                })
            }
            loadPage()
        }

        func detach() {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers.removeAll()
            isReady = false
            view = nil
        }

        private func loadPage() {
            guard let pageURL, let view else { return }
            isReady = false
            let storage = defaults.dictionary(forKey: storageKey) ?? [:]
            guard let json = jsonString(storage) else { return }
            let controller = view.configuration.userContentController
            controller.removeAllUserScripts()
            controller.addUserScript(WKUserScript(
                source: "window.fitnessNativeData = \(json);",
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            ))
            view.loadFileURL(pageURL, allowingReadAccessTo: pageURL)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(isAppPage(action.request.url) ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isReady = isAppPage(webView.url)
            refreshIfConnected()
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            loadPage()
        }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, isAppPage(view?.url) else { return }

            switch message.name {
            case "fitnessStorage":
                guard let payload = message.body as? [String: String],
                      let key = payload["key"], let value = payload["value"] else { return }
                var storage = defaults.dictionary(forKey: storageKey) ?? [:]
                storage[key] = value
                defaults.set(storage, forKey: storageKey)
            case "fitnessHealth":
                guard message.body as? String == "connect" else { return }
                isReady = true
                syncSteps(requestAccess: !defaults.bool(forKey: connectedKey))
            default:
                break
            }
        }

        private func isAppPage(_ url: URL?) -> Bool {
            guard let pageURL, let url, url.isFileURL else { return false }
            return url.standardizedFileURL == pageURL.standardizedFileURL
        }

        private func refreshIfConnected() {
            if defaults.bool(forKey: connectedKey) {
                syncSteps(requestAccess: false)
            }
        }

        private func syncSteps(requestAccess: Bool) {
            guard isReady, !isSyncing else { return }
            guard HKHealthStore.isHealthDataAvailable(),
                  let stepType = HKQuantityType.quantityType(forIdentifier: .stepCount) else {
                sendUpdate(message: "Apple «Здоровье» недоступно на этом устройстве.", error: true)
                return
            }

            isSyncing = true
            if !requestAccess {
                querySteps(stepType)
                return
            }

            health.requestAuthorization(toShare: [], read: [stepType]) { [weak self] success, _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if success {
                        self.defaults.set(true, forKey: self.connectedKey)
                        self.querySteps(stepType)
                    } else {
                        self.isSyncing = false
                        self.sendUpdate(message: "Не удалось запросить доступ к шагам в Apple «Здоровье».", error: true)
                    }
                }
            }
        }

        private func querySteps(_ type: HKQuantityType) {
            let now = Date()
            let calendar = Calendar.current
            let start = calendar.startOfDay(for: now)
            let predicate = HKQuery.predicateForSamples(withStart: start, end: now, options: .strictStartDate)
            let query = HKStatisticsQuery(quantityType: type, quantitySamplePredicate: predicate, options: .cumulativeSum) {
                [weak self] _, statistics, error in
                let steps = statistics?.sumQuantity()?.doubleValue(for: .count())
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isSyncing = false
                    if !calendar.isDate(now, inSameDayAs: Date()) {
                        self.refreshIfConnected()
                    } else if let steps, steps.isFinite, steps >= 0 {
                        let formatter = DateFormatter()
                        formatter.calendar = Calendar(identifier: .gregorian)
                        formatter.locale = Locale(identifier: "en_US_POSIX")
                        formatter.timeZone = calendar.timeZone
                        formatter.dateFormat = "yyyy-MM-dd"
                        self.sendUpdate(day: formatter.string(from: now), steps: steps.rounded())
                    } else if error != nil {
                        self.sendUpdate(message: "Не удалось прочитать шаги. Проверьте доступ приложения в «Здоровье».", error: true)
                    } else {
                        self.sendUpdate(message: "За сегодня нет доступных данных. Проверьте, что в «Здоровье» разрешено чтение шагов.")
                    }
                }
            }
            health.execute(query)
        }

        private func sendUpdate(day: String? = nil, steps: Double? = nil, message: String? = nil, error: Bool = false) {
            var update: [String: Any] = ["connected": defaults.bool(forKey: connectedKey), "error": error]
            if let day, let steps {
                update["day"] = day
                update["steps"] = steps
            }
            if let message { update["message"] = message }
            guard isReady, let json = jsonString(update) else { return }
            view?.evaluateJavaScript("window.fitnessHealthUpdate(\(json));")
        }

        private func jsonString(_ value: [String: Any]) -> String? {
            guard let data = try? JSONSerialization.data(withJSONObject: value) else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }
}
