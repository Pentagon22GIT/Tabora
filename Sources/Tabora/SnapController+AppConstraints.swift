import AppKit

extension SnapController {
    func mergedConstraintMeasurementRequest(
        existing: ConstraintMeasurementRequest?,
        identity: AppConstraintIdentity,
        displayName: String,
        windowStableIdentity: String?
    ) -> ConstraintMeasurementRequest {
        guard let existing else {
            return ConstraintMeasurementRequest(
                identity: identity,
                displayName: displayName,
                windowStableIdentity: windowStableIdentity
            )
        }
        guard existing.windowStableIdentity == nil,
              windowStableIdentity != nil else { return existing }
        return ConstraintMeasurementRequest(
            identity: identity,
            displayName: existing.displayName,
            windowStableIdentity: windowStableIdentity
        )
    }

    func presentConstraintMeasurementRequests(
        _ requests: [AppConstraintIdentity: ConstraintMeasurementRequest]
    ) {
        guard settings.constraintRecordingPromptsEnabled,
              !requests.isEmpty,
              beginConstraintPermissionPrompt() else { return }
        var measurementRequests: [ConstraintMeasurementRequest] = []
        for (identity, request) in requests.sorted(by: {
            $0.value.displayName.localizedStandardCompare($1.value.displayName)
                == .orderedAscending
        }) {
            guard request.windowStableIdentity != nil,
                  appConstraintRegistry.record(for: identity)?.snapExcluded != true else { continue }
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = L10n.format(
                "constraints.permission.title",
                request.displayName
            )
            alert.informativeText =
                L10n.text("constraints.permission.detail")
            alert.addButton(withTitle: L10n.text("common.measure"))
            let cancel = alert.addButton(withTitle: L10n.text("common.cancel"))
            cancel.keyEquivalent = "\u{1b}"
            let response = alert.runModal()
            if response == .alertFirstButtonReturn {
                measurementRequests.append(request)
            }
        }
        guard !measurementRequests.isEmpty else {
            endConstraintPermissionPrompt()
            return
        }
        // Keep input and presentation suppressed during the handoff. The
        // originating snap/resize callback unwinds before this continuation;
        // ending the prompt and beginning measurement then happen in one main
        // turn with no interactive gap and no fixed delay.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.endConstraintPermissionPrompt(refreshPresentation: false)
            self.measureAuthorizedConstraintRequests(measurementRequests)
        }
    }

    private func measureAuthorizedConstraintRequests(
        _ requests: [ConstraintMeasurementRequest]
    ) {
        guard !requests.isEmpty,
              canRefreshPresentationAfterAsyncTransaction else {
            if isConstraintPermissionPromptActive {
                endConstraintPermissionPrompt()
            }
            return
        }
        guard beginConstraintMeasurement() else {
            if canRefreshPresentationAfterAsyncTransaction {
                refreshResizeHandles()
            }
            return
        }
        permissionConstraintMeasurementIsActive = true
        let displayName = requests.count == 1
            ? requests[0].displayName
            : L10n.format("constraints.multiple_apps", requests.count)
        permissionConstraintMeasurementProgressPanel.begin(
            displayName: displayName,
            screen: NSScreen.main
        )
        measureAuthorizedConstraintRequest(
            requests,
            at: 0,
            confirmedValueCount: 0
        )
    }

    private func measureAuthorizedConstraintRequest(
        _ requests: [ConstraintMeasurementRequest],
        at index: Int,
        confirmedValueCount: Int
    ) {
        guard isConstraintMeasurementActive else { return }
        guard requests.indices.contains(index) else {
            permissionConstraintMeasurementIsActive = false
            endConstraintMeasurement()
            permissionConstraintMeasurementProgressPanel.finish(
                confirmedValueCount: confirmedValueCount,
                restoredOriginalFrame: true
            )
            return
        }
        let request = requests[index]
        guard let stableIdentity = request.windowStableIdentity,
              let window = managedVisibleWindows().first(where: {
                  $0.stableIdentity == stableIdentity
                      && windowService.isEligibleForConstraintLearning($0)
                      && appConstraintIdentityResolver.resolve($0)?.identity
                        == request.identity
              }),
              let screen = screen(containing: CGPoint(
                  x: window.frame.midX,
                  y: window.frame.midY
              ))
                ?? NSScreen.main else {
            measureAuthorizedConstraintRequest(
                requests,
                at: index + 1,
                confirmedValueCount: confirmedValueCount
            )
            return
        }

        measuredGroup = explicitGroupDepartureSnapshot(containing: stableIdentity)
        permissionConstraintMeasurementEngine.measure(
            window: window,
            screenFrame: screen.visibleFrame,
            backingScaleFactor: screen.backingScaleFactor,
            progress: { [weak self] progress in
                guard let self else { return }
                let aggregate = ConstraintMeasurementProgressPolicy
                    .aggregateFraction(
                        itemIndex: index,
                        itemCount: requests.count,
                        itemFraction: progress.fractionCompleted
                    )
                self.permissionConstraintMeasurementProgressPanel.update(
                    fractionCompleted: aggregate,
                    progress: progress,
                    displayName: request.displayName
                )
            }
        ) { [weak self] result in
            guard let self, self.isConstraintMeasurementActive else { return }
            self.appConstraintRegistry.applyExplicitMeasurement(
                result.confirmedValues,
                identity: request.identity,
                displayName: request.displayName
            )
            self.finishMeasuredGroup()
            guard result.restoredOriginalFrame else {
                self.permissionConstraintMeasurementIsActive = false
                self.endConstraintMeasurement()
                self.permissionConstraintMeasurementProgressPanel.finish(
                    confirmedValueCount: confirmedValueCount
                        + result.confirmedValues.count,
                    restoredOriginalFrame: false
                )
                return
            }
            self.measureAuthorizedConstraintRequest(
                requests,
                at: index + 1,
                confirmedValueCount: confirmedValueCount
                    + result.confirmedValues.count
            )
        }
    }
}
