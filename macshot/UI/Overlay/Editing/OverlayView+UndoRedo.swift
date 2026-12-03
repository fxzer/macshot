//
//  OverlayView+UndoRedo.swift
//  macshot
//
//  Undo/redo system for annotations and image transformations.
//

import AppKit

extension OverlayView {

    // MARK: - Public API

    func undo() {
        guard let entry = undoStack.last else { return }
        undoStack.removeLast()
        switch entry {
        case .added(let ann):
            // Undo an addition — handle batch (groupID) or single
            if let groupID = ann.groupID {
                var batch: [UndoEntry] = [.added(ann)]
                while let prev = undoStack.last, prev.annotation.groupID == groupID, case .added = prev {
                    undoStack.removeLast()
                    batch.append(prev)
                }
                for e in batch { annotations.removeAll { $0 === e.annotation } }
                if ann.tool == .number { numberCounter = max(0, numberCounter - batch.count) }
                redoStack.append(contentsOf: batch)
                clearHoverIfNeeded(batch.map { $0.annotation })
            } else {
                annotations.removeAll { $0 === ann }
                if ann.tool == .number { numberCounter = max(0, numberCounter - 1) }
                redoStack.append(.added(ann))
                clearHoverIfNeeded([ann])
            }
        case .deleted(let ann, let idx):
            // Undo a deletion — re-insert at original position (batch-aware via groupID)
            if let groupID = ann.groupID {
                var batch: [UndoEntry] = [.deleted(ann, idx)]
                while let prev = undoStack.last, prev.annotation.groupID == groupID, case .deleted = prev {
                    undoStack.removeLast()
                    batch.append(prev)
                }
                // Re-insert in original index order (batch was collected stack-first).
                for e in batch.reversed() {
                    if case .deleted(let a, let i) = e {
                        let safeIdx = min(i, annotations.count)
                        annotations.insert(a, at: safeIdx)
                        if a.tool == .number { numberCounter += 1 }
                    }
                }
                redoStack.append(contentsOf: batch)
            } else {
                let safeIdx = min(idx, annotations.count)
                annotations.insert(ann, at: safeIdx)
                if ann.tool == .number { numberCounter += 1 }
                redoStack.append(.deleted(ann, idx))
            }
        case .deletedBatch(let items, let previousSelection):
            // Undo a batch deletion without mutating Annotation.groupID.
            for (ann, idx) in items {
                let safeIdx = min(idx, annotations.count)
                annotations.insert(ann, at: safeIdx)
                if ann.tool == .number { numberCounter += 1 }
            }
            if state == .idle, let prevRect = previousSelection, !prevRect.isEmpty {
                selectionRect = prevRect
                state = .selected
                if !hasPendingAutoAction { showToolbars = true }
            }
            redoStack.append(.deletedBatch(items, previousSelection: previousSelection))
        case .propertyChange(let annotation, let snapshot):
            redoStack.append(restorePropertyChange(annotation, snapshot: snapshot))
        case .imageTransform(let snapshot):
            if let inverse = restoreImageTransform(snapshot) { redoStack.append(inverse) }
        }
        refreshAfterHistoryChange()
    }

    func redo() {
        guard let entry = redoStack.last else { return }
        redoStack.removeLast()
        switch entry {
        case .added(let ann):
            if let groupID = ann.groupID {
                var batch: [UndoEntry] = [.added(ann)]
                while let next = redoStack.last, next.annotation.groupID == groupID, case .added = next {
                    redoStack.removeLast()
                    batch.append(next)
                }
                for e in batch { annotations.append(e.annotation) }
                if ann.tool == .number { numberCounter += batch.count }
                undoStack.append(contentsOf: batch)
            } else {
                annotations.append(ann)
                if ann.tool == .number { numberCounter += 1 }
                undoStack.append(.added(ann))
            }
        case .deleted(let ann, let idx):
            // Redo a deletion — remove again (batch-aware via groupID)
            if let groupID = ann.groupID {
                var batch: [UndoEntry] = [.deleted(ann, idx)]
                while let next = redoStack.last, next.annotation.groupID == groupID, case .deleted = next {
                    redoStack.removeLast()
                    batch.append(next)
                }
                for e in batch {
                    annotations.removeAll { $0 === e.annotation }
                    if e.annotation.tool == .number { numberCounter = max(0, numberCounter - 1) }
                }
                clearHoverIfNeeded(batch.map { $0.annotation })
                undoStack.append(contentsOf: batch)
            } else {
                annotations.removeAll { $0 === ann }
                if ann.tool == .number { numberCounter = max(0, numberCounter - 1) }
                clearHoverIfNeeded([ann])
                undoStack.append(.deleted(ann, idx))
            }
        case .deletedBatch(let items, let previousSelection):
            for (ann, _) in items {
                annotations.removeAll { $0 === ann }
                if ann.tool == .number { numberCounter = max(0, numberCounter - 1) }
            }
            clearHoverIfNeeded(items.map(\.0))
            undoStack.append(.deletedBatch(items, previousSelection: previousSelection))
        case .propertyChange(let annotation, let snapshot):
            undoStack.append(restorePropertyChange(annotation, snapshot: snapshot))
        case .imageTransform(let snapshot):
            if let inverse = restoreImageTransform(snapshot) { undoStack.append(inverse) }
        }
        refreshAfterHistoryChange()
    }

    private func restorePropertyChange(_ annotation: Annotation, snapshot: Annotation) -> UndoEntry {
        let inverse = annotation.propertyChangeSnapshot()
        annotation.copyProperties(from: snapshot)
        if annotation.bakedBlurNSImage == nil {
            if annotation.tool == .loupe {
                annotation.bakeLoupe()
            } else if annotation.tool == .pixelate || annotation.tool == .blur {
                if annotation.sourceImage == nil {
                    annotation.sourceImage = screenshotImage
                    annotation.sourceImageBounds = captureDrawRect
                }
                annotation.bakePixelate()
            }
        }
        return .propertyChange(annotation: annotation, snapshot: inverse)
    }

    private func refreshAfterHistoryChange() {
        ensureCensorAndLoupeAnnotationsBaked()
        invalidateAnnotationCaches()
        cachedCompositedImage = nil
        syncToolOptionsForCurrentSelection()
        needsDisplay = true
    }

    // MARK: - Private Helpers

    func clearHoverIfNeeded(_ removed: [Annotation]) {
        if let h = hoveredAnnotation, removed.contains(where: { $0 === h }) {
            hoveredAnnotationClearTimer?.invalidate()
            hoveredAnnotationClearTimer = nil
            hoveredAnnotation = nil
        }
        selectedAnnotations.removeAll { ann in removed.contains(where: { $0 === ann }) }
    }
}
