//
//  WelcomeStepView.swift
//  Kekoso
//

import SwiftUI

/// Тексты экрана приветствия.
///
/// Обещание приватности стоит первым и сформулировано как факт, а не как маркетинговая
/// формула: это единственное отличие продукта, ради которого его выбирают, и проверяемое
/// утверждение — в конвейере распознавания нет сетевых вызовов вовсе. `promise` остаётся
/// дословным «Your voice never leaves your Mac.»: оно и сейчас правда без оговорок — про
/// перевод (Task 10) сказано на About, а не здесь, потому что промо-фраза первого экрана не то
/// место, где уместна оговорка про опциональную функцию.
///
/// `explanation` сузилась, когда появился перевод: «No account, no upload, no server» было
/// правдой для приложения целиком до `Translate Dictation`, а теперь эта строка идёт вторым
/// экраном рядом с About, где `NetworkDisclosure.translationText` честно называет вызов к
/// openrouter.ai. Молчать здесь значило бы повторить анти-паттерн «обещать в одном экране
/// тишину, которую соседний экран уже опроверг» (`.planning/memory/learnings.md`) — только
/// вместо Support/About тут была бы пара Welcome/About.
nonisolated enum WelcomeStepLogic {
    static var headline: String { Localized.text("Welcome to Kekoso") }
    static var promise: String { Localized.text("Your voice never leaves your Mac.") }
    static var explanation: String {
        Localized.text("""
            Kekoso turns speech into text right here, on this computer. \
            No account, no upload, no server — unless you turn on translation yourself. \
            Setup takes about a minute.
            """)
    }
}

/// Первый шаг онбординга.
///
/// Единственный экран, набранный по центру: у него нет содержимого, которым человек управляет,
/// — только обещание. Остальные шаги выровнены по левому краю, потому что там есть что
/// читать и с чем действовать, а центрированный текст в таких экранах замедляет чтение.
struct WelcomeStepView: View {
    var body: some View {
        VStack(spacing: 18) {
            Spacer()

            // Волна из иконки приложения, тем же градиентом: первое, что человек видел в
            // Finder, и первое, что он видит внутри — это должно быть одно и то же.
            Image(systemName: "waveform")
                .font(.system(size: 56, weight: .medium))
                .foregroundStyle(KekosoTheme.accentVertical)

            Text(WelcomeStepLogic.headline)
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(KekosoTheme.textPrimary)

            Text(WelcomeStepLogic.promise)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(KekosoTheme.periwinkle)

            Text(WelcomeStepLogic.explanation)
                .font(.system(size: 13))
                .foregroundStyle(KekosoTheme.textSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .frame(maxWidth: 360)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 28)
    }
}

#Preview("Приветствие") {
    WelcomeStepView()
        .frame(width: KekosoTheme.onboardingWindowWidth, height: 460)
        .background(KekosoTheme.windowBackground)
        .preferredColorScheme(.dark)
}
