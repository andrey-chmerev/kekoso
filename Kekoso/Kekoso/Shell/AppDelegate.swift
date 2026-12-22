//
//  AppDelegate.swift
//  Kekoso
//

import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var environment: AppEnvironment?

    /// Провайдер пункта Services «Transcribe with Kekoso» (R1, AC3) — держится здесь, а не
    /// как локальная переменная в `applicationDidFinishLaunching`: `NSApplication.servicesProvider`
    /// хранит объект `weak`-подобным образом через мост Services (задокументированного гаранта
    /// сильного удержания нет), и без сильной ссылки отсюда провайдер рисковал бы быть собран
    /// раньше, чем система вызовет его метод.
    private let transcribeService = TranscribeService()

    /// Регистрирует пункт Services при старте — до этого момента `NSApp.servicesProvider`
    /// пуст, и система не знает, кому передавать `performService(_:userData:error:)`
    /// (Pitfall 17: сама регистрация в системе может проявиться не сразу, а после `pbs -flush`
    /// или перелогина, но со стороны приложения она безусловна и однократна).
    func applicationDidFinishLaunching(_ notification: Notification) {
        transcribeService.delegate = self
        NSApp.servicesProvider = transcribeService

        // Подготовка диктовки не зависит от того, виден ли значок в строке меню.
        Task { [weak self] in
            guard let environment = self?.environment else { return }
            if AppPreferences().onboardingCompleted {
                await environment.activateDictation()
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        environment?.handleOpenedURLs(urls)
    }
}
