//
//  ImageSaveService.swift
//  macshot
//
//  统一的图片保存服务，消除重复代码
//

import AppKit
import Darwin

enum ImageSaveService {

    // MARK: - Error Types

    enum SaveError: LocalizedError {
        case encodingFailed
        case directoryCreationFailed(Error)
        case writeFailed(Error)

        var errorDescription: String? {
            switch self {
            case .encodingFailed:
                return "Failed to encode image"
            case .directoryCreationFailed(let error):
                return "Failed to create save directory: \(error.localizedDescription)"
            case .writeFailed(let error):
                return "Failed to write image: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Sync Save

    /// 同步保存图片到默认目录
    /// - Parameters:
    ///   - image: 要保存的图片
    ///   - kind: 文件名类型（截图、录制等）
    /// - Returns: 保存结果，成功时返回文件 URL
    static func saveToDefaultDirectory(
        _ image: NSImage,
        kind: FilenameOutputKind = .screenshot
    ) -> Result<URL, Error> {
        switch SaveDirectoryAccess.resolveForWriting() {
        case .success(let dirURL):
            defer { SaveDirectoryAccess.stopAccessing(url: dirURL) }
            return save(image, in: dirURL, kind: kind)
        case .failure(let error):
            return .failure(error)
        }
    }

    /// 保存图片到指定目录，文件名使用统一模板生成
    static func save(
        _ image: NSImage,
        in directoryURL: URL,
        kind: FilenameOutputKind = .screenshot
    ) -> Result<URL, Error> {
        let baseName = FilenameTemplateEngine.makeBaseName(kind: kind)
        let format = ImageEncoder.format
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        } catch {
            return .failure(SaveError.directoryCreationFailed(error))
        }
        guard let data = ImageEncoder.encode(image, as: format) else {
            return .failure(SaveError.encodingFailed)
        }

        let temporary = directoryURL.appendingPathComponent(".macshot-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        do {
            try data.write(to: temporary, options: .withoutOverwriting)
        } catch {
            return .failure(SaveError.writeFailed(error))
        }

        var suffix = 1
        while true {
            let name = suffix == 1 ? baseName : "\(baseName) \(suffix)"
            let target = directoryURL.appendingPathComponent(name).appendingPathExtension(format.fileExtension)
            let status = renamex_np(temporary.path, target.path, UInt32(RENAME_EXCL))
            if status == 0 { return .success(target) }
            let error = errno
            guard error == EEXIST else {
                return .failure(SaveError.writeFailed(NSError(domain: NSPOSIXErrorDomain, code: Int(error))))
            }
            suffix += 1
        }
    }

    /// 保存图片到指定文件路径，必要时递归创建父目录
    static func save(_ image: NSImage, to fileURL: URL, format: ImageEncoder.Format = ImageEncoder.format) -> Result<URL, Error> {
        let directoryURL = fileURL.deletingLastPathComponent()

        do {
            try FileManager.default.createDirectory(
                at: directoryURL,
                withIntermediateDirectories: true
            )
        } catch {
            return .failure(SaveError.directoryCreationFailed(error))
        }

        guard let imageData = ImageEncoder.encode(image, as: format) else {
            return .failure(SaveError.encodingFailed)
        }

        do {
            try imageData.write(to: fileURL, options: .atomic)
            return .success(fileURL)
        } catch {
            return .failure(SaveError.writeFailed(error))
        }
    }

    // MARK: - Async Save

    static func saveAsync(
        _ image: NSImage,
        to fileURL: URL,
        format: ImageEncoder.Format,
        completion: @escaping @MainActor (Result<URL, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = save(image, to: fileURL, format: format)
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// 异步保存图片到默认目录
    /// - Parameters:
    ///   - image: 要保存的图片
    ///   - kind: 文件名类型（截图、录制等）
    ///   - completion: 完成回调，在主线程执行
    static func saveToDefaultDirectoryAsync(
        _ image: NSImage,
        kind: FilenameOutputKind = .screenshot,
        completion: @escaping @MainActor (Result<URL, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = saveToDefaultDirectory(image, kind: kind)
            Task { @MainActor in
                completion(result)
            }
        }
    }
}
