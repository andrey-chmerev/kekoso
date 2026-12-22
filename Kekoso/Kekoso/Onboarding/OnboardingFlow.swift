//
//  OnboardingFlow.swift
//  Kekoso
//

import Combine
import Foundation

/// Переходы между стадиями онбординга и их место в прогресс-баре.
///
/// Порядок задаётся порядком кейсов в `OnboardingStage` и здесь только читается.
nonisolated extension OnboardingStage {
    /// Общее число шагов.
    static var totalSteps: Int { allCases.count }

    /// Номер шага, с единицы — то, что видно в прогресс-баре.
    var stepNumber: Int {
        (Self.allCases.firstIndex(of: self) ?? 0) + 1
    }

    /// Следующая стадия. `nil` — этот шаг последний.
    var next: OnboardingStage? {
        let index = Self.allCases.firstIndex(of: self) ?? 0
        let nextIndex = index + 1
        return nextIndex < Self.allCases.count ? Self.allCases[nextIndex] : nil
    }

    /// Предыдущая стадия. `nil` — этот шаг первый.
    var previous: OnboardingStage? {
        let index = Self.allCases.firstIndex(of: self) ?? 0
        return index > 0 ? Self.allCases[index - 1] : nil
    }
}

/// Машина онбординга.
///
/// Стадия сохраняется **после каждого перехода**, а не в конце. Это единственная защита от
/// повторной загрузки 483 МБ: если приложение упадёт или его закроют на шаге модели, при
/// следующем запуске человек обязан оказаться на том же шаге, а не в начале. Сохранение в
/// конце дало бы ровно противоположное — и обнаружилось бы у пользователя, а не здесь.
///
/// Переоткрытие онбординга из настроек (R8) сбрасывает флаг завершения и стадию — и **только
/// их**. Уже загруженная модель остаётся на месте.
@MainActor
final class OnboardingFlow: ObservableObject {
    /// Текущая стадия.
    @Published private(set) var stage: OnboardingStage

    /// Пройден ли онбординг целиком.
    @Published private(set) var isCompleted: Bool

    private var preferences: AppPreferences

    init(preferences: AppPreferences = AppPreferences()) {
        self.preferences = preferences
        self.stage = preferences.onboardingStage
        self.isCompleted = preferences.onboardingCompleted
    }

    /// Номер текущего шага для прогресс-бара, с единицы.
    var stepNumber: Int { stage.stepNumber }

    /// Общее число шагов.
    var totalSteps: Int { OnboardingStage.totalSteps }

    /// Доля пройденного пути в диапазоне 0...1.
    var progress: Double {
        Double(stepNumber) / Double(totalSteps)
    }

    /// Переходит к следующему шагу; на последнем — завершает онбординг.
    func advance() {
        guard let next = stage.next else {
            complete()
            return
        }
        stage = next
        preferences.onboardingStage = next
    }

    /// Возвращается на шаг назад. На первом шаге ничего не делает.
    func goBack() {
        guard let previous = stage.previous else { return }
        stage = previous
        preferences.onboardingStage = previous
    }

    /// Завершает онбординг.
    func complete() {
        isCompleted = true
        preferences.onboardingCompleted = true
    }

    /// Переоткрывает онбординг из настроек: сбрасывает флаг завершения и возвращает на
    /// первый шаг, не трогая загруженную модель (R8).
    func restart() {
        stage = .welcome
        isCompleted = false
        preferences.onboardingStage = .welcome
        preferences.onboardingCompleted = false
    }
}
