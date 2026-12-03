import AppKit

enum UndoEntry {
    case added(Annotation)
    case deleted(Annotation, Int)
    case deletedBatch([(Annotation, Int)], previousSelection: NSRect?)
    case imageTransform(ImageTransformState)
    case propertyChange(annotation: Annotation, snapshot: Annotation)

    var annotation: Annotation {
        switch self {
        case .added(let annotation), .deleted(let annotation, _):
            return annotation
        case .deletedBatch(let items, _):
            return items.first?.0 ?? Annotation(
                tool: .measure,
                startPoint: .zero,
                endPoint: .zero,
                color: .clear,
                strokeWidth: 0)
        case .propertyChange(let annotation, _):
            return annotation
        case .imageTransform:
            return Annotation(
                tool: .measure,
                startPoint: .zero,
                endPoint: .zero,
                color: .clear,
                strokeWidth: 0)
        }
    }
}
