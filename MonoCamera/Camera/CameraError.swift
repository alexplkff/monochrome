import Foundation
import CoreGraphics

struct FocusPointMapper {
    static func devicePoint(for viewPoint: CGPoint, previewSize: CGSize,
                            frameSize: CGSize) -> CGPoint? {
        guard let imageRect = imageRect(previewSize: previewSize, frameSize: frameSize),
              imageRect.contains(viewPoint) else { return nil }
        let u = (viewPoint.x - imageRect.minX) / imageRect.width
        let v = (viewPoint.y - imageRect.minY) / imageRect.height
        // Portrait buffers are rotated 90°; focus points use the unrotated sensor coordinates.
        return frameSize.height > frameSize.width
            ? CGPoint(x: v, y: 1 - u)
            : CGPoint(x: u, y: v)
    }

    static func uncroppedPoint(for devicePoint: CGPoint, zoomFactor: Double) -> CGPoint {
        CGPoint(x: 0.5 + (devicePoint.x - 0.5) / zoomFactor,
                y: 0.5 + (devicePoint.y - 0.5) / zoomFactor)
    }

    static func viewPoint(for uncroppedPoint: CGPoint, zoomFactor: Double,
                          previewSize: CGSize, frameSize: CGSize) -> CGPoint? {
        guard let imageRect = imageRect(previewSize: previewSize, frameSize: frameSize) else { return nil }
        let x = 0.5 + (uncroppedPoint.x - 0.5) * zoomFactor
        let y = 0.5 + (uncroppedPoint.y - 0.5) * zoomFactor
        guard (0...1).contains(x), (0...1).contains(y) else { return nil }
        let portrait = frameSize.height > frameSize.width
        return CGPoint(x: imageRect.minX + (portrait ? 1 - y : x) * imageRect.width,
                       y: imageRect.minY + (portrait ? x : y) * imageRect.height)
    }

    static func imageRect(previewSize: CGSize, frameSize: CGSize) -> CGRect? {
        guard previewSize.width > 0, previewSize.height > 0,
              frameSize.width > 0, frameSize.height > 0 else { return nil }
        let scale = min(previewSize.width / frameSize.width, previewSize.height / frameSize.height)
        let imageSize = CGSize(width: frameSize.width * scale, height: frameSize.height * scale)
        return CGRect(x: (previewSize.width - imageSize.width) / 2,
                      y: (previewSize.height - imageSize.height) / 2,
                      width: imageSize.width, height: imageSize.height)
    }
}

enum CameraError: LocalizedError, Sendable {
    case permissionDenied
    case unavailable
    case flashUnavailable
    case rawUnavailable
    case configurationFailed
    case invalidPhoto
    case photoProcessingFailed
    case libraryPermissionDenied
    case saveFailed
    case profileSaveFailed
    case slitExportOutOfSpace
    case slitWriteInterrupted
    case slitLowMemory
    case slitDraftSaveFailed
    case slitSaveUnconfirmed
    case slitFrameRateUnavailable
    case exposureQueueFull

    var errorDescription: String? {
        switch self {
        case .permissionDenied: "Разрешите доступ к камере в настройках iPhone."
        case .unavailable: "Камера сейчас недоступна."
        case .flashUnavailable: "Вспышка сейчас недоступна. Выключите её или попробуйте позже."
        case .rawUnavailable: "RAW недоступен. Выберите другой объектив или зум либо выключите RAW."
        case .configurationFailed: "Не удалось настроить камеру."
        case .invalidPhoto, .photoProcessingFailed: "Не удалось обработать снимок."
        case .libraryPermissionDenied: "Разрешите добавление фото в медиатеку."
        case .saveFailed: "Не удалось сохранить снимки в Фото."
        case .profileSaveFailed: "Не удалось сохранить изменения профиля. Попробуйте снова."
        case .slitExportOutOfSpace: "Недостаточно места для обработки снимка. Освободите место и повторите сохранение."
        case .slitWriteInterrupted: "Запись прервана. Доступна часть прохода. Проверьте свободное место."
        case .slitLowMemory: "Недостаточно оперативной памяти. Черновик сохранён. Повторите сохранение позже."
        case .slitDraftSaveFailed: "Не удалось сохранить щелевой снимок в приложении. Освободите место и повторите сохранение."
        case .slitSaveUnconfirmed: "Проверьте наличие снимка в «Фото» перед повторным сохранением."
        case .slitFrameRateUnavailable: "Эта частота кадров недоступна для активного объектива. Выберите другую частоту."
        case .exposureQueueFull: "Завершите или повторите сохранение предыдущих композиций."
        }
    }
}
