//
//  ModelLayoutCheck.swift
//  Kekoso
//

import Foundation

/// Строгая структурная проверка каталога установленной модели — отличает целую установку от
/// оборванной загрузки.
///
/// Зачем отдельная функция, когда у каждого семейства есть свой `modelsExist`. У FluidAudio
/// две разные строгости под одним именем: `SenseVoiceModels.modelsExist` уходит в
/// `ModelCache.isCacheComplete` (требует `coremldata.bin` внутри каждого `.mlmodelc`, отвергает
/// остатки `*.partial`), а `AsrModels.modelsExist` — голая проверка существования путей.
/// Разъехалось это на версии 0.15.6, и разъехалось молча: `ModelCache` в пакете `internal`,
/// переиспользовать его нельзя. У WhisperKit собственной проверки нет вовсе.
///
/// Цена расхождения — не косметическая. Parakeet стоит и под диктовкой по умолчанию, и под
/// всей очередью файлов: оборванная загрузка проходила нестрогий `verify`, показывалась в
/// библиотеке установленной, выбиралась резолвером активной модели и падала уже на `prepare()`.
/// А при открытом окне загрузки (`ModelDownloadScope.allowingNetwork` снимает офлайн-флаг на
/// весь процесс) `AsrModels.load` вместо падения молча дозагружал недостающее из сети — мимо
/// UI библиотеки и мимо главного обещания продукта.
///
/// Проверка намеренно семейство-независимая: она не знает списка обязательных файлов (его
/// знает `modelsExist` каждого семейства) и отвечает на другой вопрос — «то, что уже лежит на
/// диске, дописано до конца?». Оба вопроса нужны, и задаются они рядом.
nonisolated enum ModelLayoutCheck {
    /// `true`, когда каталог модели выглядит дописанным до конца.
    ///
    /// Требования: каталог существует; в нём есть хотя бы один `.mlmodelc`; каждый `.mlmodelc` —
    /// каталог с `coremldata.bin` внутри; нигде под ним не осталось `*.partial` от прерванной
    /// докачки по `Range`.
    static func isIntact(at directory: URL, fileManager: FileManager = .default) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            return false
        }

        guard let walker = fileManager.enumerator(at: directory, includingPropertiesForKeys: nil) else {
            return false
        }

        var compiledModelsFound = 0
        for case let item as URL in walker {
            if item.pathExtension == "partial" {
                return false
            }
            guard item.pathExtension == "mlmodelc" else { continue }

            var itemIsDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: item.path, isDirectory: &itemIsDirectory),
                  itemIsDirectory.boolValue,
                  fileManager.fileExists(atPath: item.appendingPathComponent("coremldata.bin").path)
            else {
                return false
            }
            compiledModelsFound += 1
        }

        return compiledModelsFound > 0
    }
}
