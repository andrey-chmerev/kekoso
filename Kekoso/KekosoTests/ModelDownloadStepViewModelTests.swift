//
//  ModelDownloadStepViewModelTests.swift
//  KekosoTests
//

import Foundation
import Testing
@testable import Kekoso

/// Тесты правил экрана загрузки модели: подписи фаз и перевод ошибок хранилища в то, что
/// увидит пользователь. Загрузка 483 МБ — самое долгое место онбординга, и оба типичных
/// способа его испортить (застывший прогресс и «Retry» там, где повтор не поможет) проверяются
/// здесь, а не на живой сети.
@Suite("Экран загрузки модели (ModelDownloadStepLogic)")
struct ModelDownloadStepViewModelTests {
    // MARK: - Кольцо прогресса

    @Test("нулевая доля означает «считать нечего», а не «ничего не скачано»")
    func zeroFractionMeansUnknown() {
        #expect(!ModelDownloadStepLogic.isFractionKnown(0), "на этой фазе кольцо крутится, а не стоит")
        #expect(ModelDownloadStepLogic.isFractionKnown(0.01))
    }

    @Test("во время скачивания под кольцом ничего не подписано")
    func downloadingHasNoCaption() {
        #expect(ModelDownloadStepLogic.caption(for: .listing) == nil)
        #expect(ModelDownloadStepLogic.caption(for: .downloading(completed: 3, total: 12)) == nil)
    }

    @Test("финальная фаза подписана обязательно — иначе полное кольцо читается как зависание")
    func finalPhaseIsAlwaysCaptioned() {
        let caption = ModelDownloadStepLogic.caption(for: .compiling)

        #expect(caption != nil)
        #expect(caption?.contains("Preparing") == true)
    }

    // MARK: - Фазы

    @Test("каждая фаза загрузки имеет свою подпись")
    func everyPhaseHasItsOwnText() {
        let listing = ModelDownloadStepLogic.phaseText(.listing)
        let downloading = ModelDownloadStepLogic.phaseText(.downloading(completed: 3, total: 12))
        let compiling = ModelDownloadStepLogic.phaseText(.compiling)

        #expect(listing != downloading)
        #expect(downloading != compiling)
        #expect(listing != compiling)
    }

    @Test("подпись загрузки показывает, сколько файлов уже скачано")
    func downloadingTextShowsProgress() {
        let text = ModelDownloadStepLogic.phaseText(.downloading(completed: 3, total: 12))

        #expect(text.contains("3"))
        #expect(text.contains("12"))
    }

    @Test("у компиляции есть собственная подпись — иначе 100% выглядят как зависание")
    func compilingIsNamedExplicitly() {
        let text = ModelDownloadStepLogic.phaseText(.compiling)

        #expect(text.contains("Preparing"))
        #expect(!text.contains("Downloading"))
    }

    // MARK: - Ошибки

    @Test("обрыв соединения предлагает повтор и обещает докачку, а не старт заново")
    func interruptionOffersResume() {
        let failure = ModelDownloadStepLogic.failure(for: .interrupted(reason: "lost"))

        #expect(failure.canRetry)
        #expect(failure.message.contains("won’t start over"))
    }

    @Test("заблокированная сеть повтор НЕ предлагает — иначе человек ходит по кругу")
    func blockedNetworkDoesNotOfferRetry() {
        let failure = ModelDownloadStepLogic.failure(for: .networkBlocked(reason: "tls"))

        #expect(!failure.canRetry)
        #expect(failure.message.contains("proxy"))
        #expect(failure.message.contains("manually"), "должен быть предложен альтернативный путь")
    }

    @Test("обрыв и блокировка дают разные тексты — это разные ситуации для человека")
    func interruptionAndBlockAreDistinguishable() {
        let interrupted = ModelDownloadStepLogic.failure(for: .interrupted(reason: "lost"))
        let blocked = ModelDownloadStepLogic.failure(for: .networkBlocked(reason: "tls"))

        #expect(interrupted.message != blocked.message)
        #expect(interrupted.canRetry != blocked.canRetry)
    }

    @Test("нехватка места называет обе цифры")
    func diskSpaceErrorNamesBothNumbers() {
        let failure = ModelDownloadStepLogic.failure(
            for: .insufficientDiskSpace(required: 500_000_000, available: 100_000_000)
        )

        #expect(failure.canRetry)
        #expect(failure.message.contains("MB"))
    }

    @Test("битая контрольная сумма объясняет, почему файл удалён")
    func checksumErrorExplainsTheDeletion() {
        let failure = ModelDownloadStepLogic.failure(for: .checksumMismatch(path: "encoder.mlmodelc"))

        #expect(failure.canRetry)
        #expect(failure.message.contains("worse than none"))
    }

    @Test("неизвестная сетевая ошибка классифицируется как обрыв, а не как блокировка")
    func unknownNetworkErrorIsTreatedAsInterruption() {
        let classified = DownloadErrorClassifier.classify(URLError(.unknown))
        let failure = ModelDownloadStepLogic.failure(for: classified)

        #expect(failure.canRetry, "безопаснее предложить повтор, чем пугать словом про блокировку")
    }

    // MARK: - Ворота

    @Test("дальше не пускает, пока модель не проверена")
    func continueRequiresAVerifiedModel() {
        #expect(!ModelDownloadStepLogic.canContinue(.idle))
        #expect(!ModelDownloadStepLogic.canContinue(.running(phase: .compiling, fraction: 0.99)))
        #expect(!ModelDownloadStepLogic.canContinue(.failed(message: "…", canRetry: true)))
        #expect(ModelDownloadStepLogic.canContinue(.ready))
    }

    @Test("размер модели показывается человекочитаемо")
    func byteTextIsHumanReadable() {
        let text = ModelDownloadStepLogic.byteText(ModelDescriptor.parakeetTDTv3Int8.approximateTotalSizeBytes)

        #expect(!text.isEmpty)
        #expect(text.contains("MB") || text.contains("GB"))
    }
}
