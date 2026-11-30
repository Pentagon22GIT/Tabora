import AppKit

enum ConstraintMeasurementBoundOutcome: Equatable {
    case confirmed(CGFloat)
    case noMeasurableBound
    case indeterminate
}

struct ConstraintMeasurementResult: Equatable {
    let outcomes: [AppConstraintBound: ConstraintMeasurementBoundOutcome]
    let restoredOriginalFrame: Bool

    var confirmedValues: [AppConstraintBound: CGFloat] {
        Dictionary(uniqueKeysWithValues: outcomes.compactMap { bound, outcome in
            guard case .confirmed(let value) = outcome else { return nil }
            return (bound, value)
        })
    }
}

enum ConstraintMeasurementPhase: Equatable {
    case preparing
    case measuring(AppConstraintBound)
    case restoringOriginalFrame
}

struct ConstraintMeasurementProgress: Equatable {
    let fractionCompleted: Double
    let phase: ConstraintMeasurementPhase
}

enum ConstraintMeasurementProgressPolicy {
    static func boundFraction(
        index: Int,
        boundCount: Int,
        fractionWithinBound: Double
    ) -> Double {
        guard boundCount > 0 else { return 0.94 }
        let safeIndex = min(max(index, 0), boundCount)
        let within = min(max(fractionWithinBound, 0), 1)
        let completed = Double(safeIndex) + within
        return min(0.94, 0.06 + (completed / Double(boundCount)) * 0.88)
    }

    static func aggregateFraction(
        itemIndex: Int,
        itemCount: Int,
        itemFraction: Double
    ) -> Double {
        guard itemCount > 0 else { return 1 }
        let safeIndex = min(max(itemIndex, 0), itemCount)
        let within = min(max(itemFraction, 0), 1)
        return min(max((Double(safeIndex) + within) / Double(itemCount), 0), 1)
    }
}

/// Explicit/user-authorized constraint verification. Measurement is deliberately
/// separate from passive runtime learning: every bound is isolated to one axis,
/// an indeterminate observation never overwrites persistent evidence, and a
/// minimum is probed directly above the system-limit ambiguity band.
final class ConstraintMeasurementEngine {
    private let windowService: AXWindowService
    private var generation: UInt64 = 0
    private var activeSnapshot: WindowSnapshot?

    init(windowService: AXWindowService) {
        self.windowService = windowService
    }

    func cancel(completion: @escaping (Bool) -> Void) {
        generation &+= 1
        guard let snapshot = activeSnapshot else {
            completion(true)
            return
        }
        let cancellationGeneration = generation
        windowService.cancelFrameOperation(for: snapshot.element)
        windowService.restore(snapshot) { [weak self] restored in
            guard let self, self.generation == cancellationGeneration else { completion(false); return }
            self.activeSnapshot = nil
            completion(restored)
        }
    }

    func measure(
        window: ManagedWindow,
        screenFrame: CGRect,
        backingScaleFactor: CGFloat,
        progress: ((ConstraintMeasurementProgress) -> Void)? = nil,
        completion: @escaping (ConstraintMeasurementResult) -> Void
    ) {
        generation &+= 1
        let measurementGeneration = generation
        // The window chooser and confirmation alert may have been open while
        // the client was moving. Snapshot the actual starting frame.
        guard let current = windowService.refreshed(window),
              windowService.constraintLearningEligibilityObservation(current, includeReadOnlySize: true) == .available else {
            completion(ConstraintMeasurementResult(outcomes: [:], restoredOriginalFrame: true))
            return
        }
        let original = windowService.snapshot(current)
        let epsilon = SystemGeometryPolicy.measurementEpsilon(
            backingScaleFactor: backingScaleFactor
        )
        let bounds = AppConstraintBound.allCases
        var outcomes: [AppConstraintBound: ConstraintMeasurementBoundOutcome] = [:]

        func report(
            _ fractionCompleted: Double,
            phase: ConstraintMeasurementPhase
        ) {
            guard measurementGeneration == self.generation else { return }
            progress?(ConstraintMeasurementProgress(
                fractionCompleted: min(max(fractionCompleted, 0), 1),
                phase: phase
            ))
        }

        if windowService.hasReadOnlySize(current) {
            // No AX writes for a read-only size. Require a semantic AX answer,
            // an eligible live window and matching physical geometry.
            let verified = windowService.windowServerFrame(current).map {
                Self.framesApproximatelyEqual($0, original.frame, epsilon: epsilon)
            } == true
            if verified {
                for bound in bounds {
                    outcomes[bound] = .confirmed(bound.isWidth ? original.frame.width : original.frame.height)
                }
            }
            report(1, phase: .preparing)
            completion(ConstraintMeasurementResult(outcomes: outcomes, restoredOriginalFrame: true))
            return
        }
        activeSnapshot = original
        var stationaryBounds = Set<AppConstraintBound>()

        var probesForCurrentBound = 0

        func boundProgress(
            index: Int,
            fractionWithinBound: Double
        ) -> Double {
            // Leave explicit room for baseline preparation and the final
            // reliable restore. A progress value is presentation only and
            // never changes the measurement/restore transaction order.
            return ConstraintMeasurementProgressPolicy.boundFraction(
                index: index,
                boundCount: bounds.count,
                fractionWithinBound: fractionWithinBound
            )
        }

        func finish() {
            guard measurementGeneration == self.generation else { return }
            report(0.96, phase: .restoringOriginalFrame)
            self.windowService.restore(original) { restored in
                guard measurementGeneration == self.generation else { return }
                self.activeSnapshot = nil
                if restored, self.windowService.windowServerFrame(current).map({
                    Self.framesApproximatelyEqual($0, original.frame, epsilon: epsilon)
                }) == true {
                    for (minimum, maximum) in [(AppConstraintBound.minWidth, AppConstraintBound.maxWidth), (.minHeight, .maxHeight)]
                        where stationaryBounds.contains(minimum) && stationaryBounds.contains(maximum) {
                        let length = minimum.isWidth ? original.frame.width : original.frame.height
                        outcomes[minimum] = .confirmed(length)
                        outcomes[maximum] = .confirmed(length)
                    }
                }
                report(1, phase: .restoringOriginalFrame)
                completion(ConstraintMeasurementResult(
                    outcomes: outcomes,
                    restoredOriginalFrame: restored
                ))
            }
        }

        func restoreThenContinue(_ index: Int) {
            guard measurementGeneration == self.generation else { return }
            self.windowService.setFrameAnchoredObserved(
                original.frame,
                sizeConstraintAnchor: CGPoint(x: 0.5, y: 0.5),
                requiredCommitSizeAxes: [.width, .height],
                skipInitialWriteWhenVerified: true,
                for: original.element,
                pid: original.pid
            ) { observation in
                guard measurementGeneration == self.generation else { return }
                guard observation.acceptedFrameIsSettled,
                      observation.liveness == .alive,
                      let acceptedFrame = observation.acceptedFrame,
                      Self.framesApproximatelyEqual(
                          acceptedFrame,
                          original.frame,
                          epsilon: max(epsilon, 1)
                      ) else {
                    // Never continue a multi-bound calibration from a window
                    // that failed to return to the exact pre-measurement
                    // baseline. Finish immediately and let the final reliable
                    // restore own recovery of the original geometry.
                    finish()
                    return
                }
                measureBound(index)
            }
        }

        func recordAndContinue(
            _ outcome: ConstraintMeasurementBoundOutcome,
            bound: AppConstraintBound,
            nextIndex: Int
        ) {
            outcomes[bound] = outcome
            if nextIndex == bounds.count { finish() } else { restoreThenContinue(nextIndex) }
        }

        func probeBound(_ bound: AppConstraintBound, index: Int,
                        lastAccepted: CGFloat, rejected: CGFloat? = nil, verifiedMotion: Bool = false, tryNeighbor: Bool = false) {
            guard measurementGeneration == generation else { return }
            let initial = bound.isWidth ? original.frame.width : original.frame.height
            let requested: CGFloat
            if let rejected {
                let step = ceil(epsilon) + 1
                if tryNeighbor && abs(lastAccepted - rejected) > step * 2 {
                    requested = lastAccepted + (bound.isMinimum ? -step : step)
                } else {
                    requested = floor((lastAccepted + rejected) / 2)
                }
                if abs(lastAccepted - requested) <= epsilon || abs(lastAccepted - rejected) <= max(1, epsilon)
                    || requested <= min(lastAccepted, rejected) || requested >= max(lastAccepted, rejected) {
                    if verifiedMotion || abs(lastAccepted - initial) > epsilon {
                        recordAndContinue(.confirmed(lastAccepted), bound: bound, nextIndex: index + 1)
                        return
                    }
                    let opposite: AppConstraintBound = bound.isWidth
                        ? (bound.isMinimum ? .maxWidth : .minWidth)
                        : (bound.isMinimum ? .maxHeight : .minHeight)
                    if stationaryBounds.contains(opposite) {
                        // Both directions now have near and far refusals. The
                        // opposite-direction check was made from this baseline.
                        stationaryBounds.insert(bound)
                        recordAndContinue(.indeterminate, bound: bound, nextIndex: index + 1)
                        return
                    }
                    // It may have started exactly at the limit. Approach from
                    // another reachable size before calling that a measurement.
                    let visible = bound.isWidth ? screenFrame.width : screenFrame.height
                    let offset = max(8, 4 * epsilon)
                    let alternate = bound.isMinimum ? min(visible, initial + offset) : max(1, initial - offset)
                    guard abs(alternate - initial) > epsilon else {
                        recordAndContinue(.indeterminate, bound: bound, nextIndex: index + 1)
                        return
                    }
                    let target = Self.targetFrame(for: bound, activeLength: alternate,
                                                  originalFrame: original.frame, screenFrame: screenFrame)
                    windowService.setFrameAnchoredObserved(target, sizeConstraintAnchor: CGPoint(x: 0, y: 1),
                        requiredCommitSizeAxes: bound.isWidth ? [.width] : [.height],
                        for: original.element, pid: original.pid) { observation in
                        guard measurementGeneration == self.generation else { return }
                        guard Self.observationAcceptedRequestedActiveLength(bound: bound, observation: observation, epsilon: epsilon) else {
                            if let accepted = Self.confirmedValue(for: opposite, observation: observation,
                                                                  epsilon: epsilon, screenFrame: screenFrame),
                               abs(accepted - initial) <= epsilon {
                                stationaryBounds.insert(bound)
                            }
                            recordAndContinue(.indeterminate, bound: bound, nextIndex: index + 1)
                            return
                        }
                        probeBound(bound, index: index, lastAccepted: alternate,
                                   rejected: rejected, verifiedMotion: true)
                    }
                    return
                }
            } else if bound.isMinimum {
                let safeFloor = SystemGeometryPolicy.minimumWindowLength + epsilon * 2 + 1
                guard initial > safeFloor + epsilon else {
                    recordAndContinue(.noMeasurableBound, bound: bound, nextIndex: index + 1)
                    return
                }
                requested = safeFloor
            } else {
                requested = bound.isWidth ? screenFrame.width : screenFrame.height
            }
            probesForCurrentBound += 1
            let withinBound = 1 - 1 / Double(probesForCurrentBound)
            report(boundProgress(index: index, fractionWithinBound: withinBound), phase: .measuring(bound))
            let target = Self.targetFrame(for: bound, activeLength: requested,
                                         originalFrame: original.frame, screenFrame: screenFrame)
            windowService.setFrameAnchoredObserved(target, sizeConstraintAnchor: CGPoint(x: 0, y: 1),
                requiredCommitSizeAxes: bound.isWidth ? [.width] : [.height],
                for: original.element, pid: original.pid) { observation in
                guard measurementGeneration == self.generation else { return }
                if Self.observationAcceptedRequestedActiveLength(bound: bound, observation: observation, epsilon: epsilon) {
                    if let rejected {
                        probeBound(bound, index: index, lastAccepted: requested, rejected: rejected, verifiedMotion: verifiedMotion)
                    } else {
                        recordAndContinue(.noMeasurableBound, bound: bound, nextIndex: index + 1)
                    }
                } else if let size = Self.confirmedValue(for: bound, observation: observation,
                                                          epsilon: epsilon, screenFrame: screenFrame) {
                    if abs(size - lastAccepted) <= epsilon {
                        // A refused write can leave the previous size untouched.
                        // Probe between the last reachable and refused sizes.
                        probeBound(bound, index: index, lastAccepted: lastAccepted, rejected: requested,
                                   verifiedMotion: verifiedMotion, tryNeighbor: rejected == nil)
                    } else if size >= min(lastAccepted, requested), size <= max(lastAccepted, requested) {
                        recordAndContinue(.confirmed(size), bound: bound, nextIndex: index + 1)
                    } else {
                        recordAndContinue(.indeterminate, bound: bound, nextIndex: index + 1)
                    }
                } else {
                    recordAndContinue(.indeterminate, bound: bound, nextIndex: index + 1)
                }
            }
        }

        func measureBound(_ index: Int) {
            guard measurementGeneration == self.generation else { return }
            guard index < bounds.count else {
                finish()
                return
            }
            guard self.windowService.windowLiveness(
                element: original.element,
                pid: original.pid
            ) == .alive else {
                finish()
                return
            }

            let bound = bounds[index]
            probesForCurrentBound = 0
            report(
                boundProgress(index: index, fractionWithinBound: 0),
                phase: .measuring(bound)
            )
            let originalLength = bound.isWidth ? original.frame.width : original.frame.height
            probeBound(bound, index: index, lastAccepted: originalLength)
        }

        report(0.02, phase: .preparing)
        restoreThenContinue(0)
    }

    static func confirmedValue(
        for bound: AppConstraintBound,
        observation: AXFrameMutationObservation,
        epsilon: CGFloat,
        screenFrame: CGRect
    ) -> CGFloat? {
        guard observation.mutationWasSent,
              observation.sizeMutationSucceeded,
              observation.acceptedFrameIsSettled,
              observation.liveness == .alive,
              let accepted = observation.acceptedFrame
        else { return nil }

        let requested = observation.requestedFrame
        let activeRequested = bound.isWidth ? requested.width : requested.height
        let activeAccepted = bound.isWidth ? accepted.width : accepted.height
        let orthogonalRequested = bound.isWidth ? requested.height : requested.width
        let orthogonalAccepted = bound.isWidth ? accepted.height : accepted.width

        guard abs(orthogonalAccepted - orthogonalRequested) <= epsilon else {
            return nil
        }

        if abs(activeAccepted - activeRequested) > epsilon {
            guard observation.settlementEvidence
                .authorizesPersistentConstraintLearning else { return nil }
        }

        if bound.isMinimum {
            // A request inside the system ambiguity band is not app-specific
            // evidence. Explicit measurement keeps its smallest request above this band.
            guard activeRequested > SystemGeometryPolicy.minimumWindowLength + epsilon,
                  activeAccepted > activeRequested + epsilon else { return nil }
            return activeAccepted
        }

        let usableLength = bound.isWidth ? screenFrame.width : screenFrame.height
        guard activeRequested <= usableLength + epsilon,
              activeAccepted < activeRequested - epsilon,
              activeAccepted < usableLength - epsilon
        else { return nil }
        return activeAccepted
    }

    private static func observationAcceptedRequestedActiveLength(
        bound: AppConstraintBound,
        observation: AXFrameMutationObservation,
        epsilon: CGFloat
    ) -> Bool {
        guard observation.mutationWasSent,
              observation.sizeMutationSucceeded,
              observation.acceptedFrameIsSettled,
              observation.liveness == .alive,
              let accepted = observation.acceptedFrame else { return false }
        let requested = observation.requestedFrame
        let activeRequested = bound.isWidth ? requested.width : requested.height
        let activeAccepted = bound.isWidth ? accepted.width : accepted.height
        let orthogonalRequested = bound.isWidth ? requested.height : requested.width
        let orthogonalAccepted = bound.isWidth ? accepted.height : accepted.width
        return abs(activeAccepted - activeRequested) <= epsilon
            && abs(orthogonalAccepted - orthogonalRequested) <= epsilon
    }

    private static func framesApproximatelyEqual(
        _ lhs: CGRect,
        _ rhs: CGRect,
        epsilon: CGFloat
    ) -> Bool {
        abs(lhs.minX - rhs.minX) <= epsilon
            && abs(lhs.minY - rhs.minY) <= epsilon
            && abs(lhs.width - rhs.width) <= epsilon
            && abs(lhs.height - rhs.height) <= epsilon
    }

    private static func targetFrame(
        for bound: AppConstraintBound,
        activeLength: CGFloat,
        originalFrame: CGRect,
        screenFrame: CGRect
    ) -> CGRect {
        var target = originalFrame
        switch bound {
        case .minWidth:
            target.size.width = activeLength
            target.origin.x = max(screenFrame.minX, min(originalFrame.minX, screenFrame.maxX - target.width))
        case .minHeight:
            target.size.height = activeLength
            target.origin.y = min(screenFrame.maxY, max(originalFrame.maxY, screenFrame.minY + target.height)) - target.height
        case .maxWidth:
            target.origin.x = screenFrame.minX
            target.size.width = activeLength
        case .maxHeight:
            target.origin.y = screenFrame.minY
            target.size.height = activeLength
        }
        return target
    }
}
