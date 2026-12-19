import Foundation

private struct ConstraintStoreEnvelope: Codable {
    let schemaVersion: Int
    let records: [AppConstraintRecord]
}

final class ConstraintStore {
    static let schemaVersion = 1

    private let fileURL: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    // Set only after distinguishing first launch from a failed or incompatible read.
    private var canSave = false
    // Deprecated fields are opaque to the runtime and survive ordinary saves.
    private var obsoleteValues: [String: [String: Any]] = [:]
    private var unreadableRecords: [Any] = []

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.homeDirectoryForCurrentUser
            let bundleDomain = Bundle.main.bundleIdentifier ?? "unbundled"
            self.fileURL = base
                .appendingPathComponent("Tabora", isDirectory: true)
                .appendingPathComponent(bundleDomain, isDirectory: true)
                .appendingPathComponent("constraints-v1.json", isDirectory: false)
        }
        encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
    }

    func loadRecords() -> [AppConstraintRecord] {
        canSave = false
        obsoleteValues.removeAll()
        unreadableRecords.removeAll()
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            canSave = true
            return []
        } catch {
            return []
        }

        // Decode records independently so a single corrupt record cannot make
        // every learned application constraint disappear.
        guard let root = try? JSONSerialization.jsonObject(with: data),
              let object = root as? [String: Any],
              (object["schemaVersion"] as? Int) == Self.schemaVersion,
              let rawRecords = object["records"] as? [Any] else {
            return []
        }

        canSave = true
        return rawRecords.compactMap { raw -> AppConstraintRecord? in
            guard JSONSerialization.isValidJSONObject(raw),
                  let recordData = try? JSONSerialization.data(withJSONObject: raw),
                  let record = try? decoder.decode(
                      AppConstraintRecord.self,
                      from: recordData
                  ), Self.isValid(record) else {
                unreadableRecords.append(raw)
                return nil
            }
            if let fields = raw as? [String: Any] {
                let legacy = fields.filter { ObsoleteSettings.appRecordKeys.contains($0.key) }
                if !legacy.isEmpty { obsoleteValues[record.identity.storageKey] = legacy }
            }
            return record
        }
    }

    func saveRecords(_ records: [AppConstraintRecord]) throws {
        guard canSave else { throw CocoaError(.fileReadCorruptFile) }
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        let sorted = records.sorted { $0.identity.storageKey < $1.identity.storageKey }
        let envelope = ConstraintStoreEnvelope(
            schemaVersion: Self.schemaVersion,
            records: sorted
        )
        var data = try encoder.encode(envelope)
        if !unreadableRecords.isEmpty || !obsoleteValues.isEmpty {
            guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  var encoded = root["records"] as? [[String: Any]] else { throw CocoaError(.coderInvalidValue) }
            for (index, record) in sorted.enumerated() {
                if let legacy = obsoleteValues[record.identity.storageKey] {
                    encoded[index].merge(legacy) { current, _ in current }
                }
            }
            root["records"] = (encoded as [Any]) + unreadableRecords
            data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        }
        try data.write(to: fileURL, options: [.atomic])
        let keys = Set(sorted.map { $0.identity.storageKey })
        obsoleteValues = obsoleteValues.filter { keys.contains($0.key) }
    }

    // A nil result means the current document needs no write at all.
    static func removingObsoleteFields(from data: Data) throws -> Data? {
        guard var root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              root["schemaVersion"] as? Int == Self.schemaVersion,
              var records = root["records"] as? [Any] else { throw CocoaError(.fileReadCorruptFile) }
        var changed = false
        for index in records.indices {
            guard var fields = records[index] as? [String: Any] else { continue }
            for key in ObsoleteSettings.appRecordKeys where fields.removeValue(forKey: key) != nil { changed = true }
            records[index] = fields
        }
        guard changed else { return nil }
        root["records"] = records
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    }

    func didCleanObsoleteFields() {
        obsoleteValues.removeAll()
        unreadableRecords = unreadableRecords.map { raw in
            guard let fields = raw as? [String: Any] else { return raw }
            return fields.filter { !ObsoleteSettings.appRecordKeys.contains($0.key) }
        }
    }

    private static func isValid(_ record: AppConstraintRecord) -> Bool {
        guard !record.identity.bundleIdentifier.isEmpty,
              !record.identity.signingRequirement.isEmpty else { return false }
        for bound in AppConstraintBound.allCases {
            switch record.state(for: bound) {
            case .unknown:
                continue
            case .candidate(let candidate):
                guard candidate.value.isFinite, candidate.value > 0,
                      candidate.observations > 0 else { return false }
            case .known(let known):
                guard known.value.isFinite, known.value > 0 else { return false }
            }
        }
        return record.hasValidKnownRanges
    }
}

final class AppConstraintRegistry {
    static let shared = AppConstraintRegistry(store: ConstraintStore())

    private let store: ConstraintStore
    private var recordsByKey: [String: AppConstraintRecord]
    private(set) var excludedIdentities = Set<AppConstraintIdentity>()
    private(set) var restrictedInputs = Set<SnapRestriction>()
    private(set) var generation: UInt64 = 0

    init(store: ConstraintStore) {
        self.store = store
        recordsByKey = Dictionary(
            store.loadRecords().map { ($0.identity.storageKey, $0) },
            uniquingKeysWith: { newer, _ in newer }
        )
        refreshExcludedIdentities()
    }

    var records: [AppConstraintRecord] {
        recordsByKey.values.sorted {
            $0.displayName.localizedStandardCompare($1.displayName)
                == .orderedAscending
        }
    }

    func record(for identity: AppConstraintIdentity) -> AppConstraintRecord? {
        recordsByKey[identity.storageKey]
    }

    func limits(for identity: AppConstraintIdentity) -> AppConstraintLimits {
        var limits = AppConstraintLimits.unknown
        if let record = record(for: identity) {
            for bound in AppConstraintBound.allCases {
                limits.set(record.knownValue(for: bound), for: bound)
            }
        }
        return limits
    }

    @discardableResult
    func ensureRecord(
        identity: AppConstraintIdentity,
        displayName: String
    ) -> AppConstraintRecord {
        if var existing = recordsByKey[identity.storageKey] {
            if existing.displayName != displayName || existing.dormant {
                existing.displayName = displayName
                existing.dormant = false
                existing.updatedAt = Date()
                commit(existing)
            }
            return existing
        }
        let record = AppConstraintRecord(
            identity: identity,
            displayName: displayName
        )
        commit(record)
        return record
    }

    func didCleanObsoleteFields() {
        store.didCleanObsoleteFields()
    }

    func registerApp(identity: AppConstraintIdentity, displayName: String) throws {
        guard record(for: identity) == nil else { return }
        var next = recordsByKey
        next[identity.storageKey] = AppConstraintRecord(identity: identity, displayName: displayName)
        try saveManagementChanges(next)
    }

    // Commit the user's initial choices together, preserving any existing record.
    func registerSizes(_ choices: [SetupApplication]) throws {
        var next = recordsByKey
        for app in choices where next[app.identity.storageKey] == nil {
            let bounds: [AppConstraintBound: ConstraintBoundState] = [
                .minWidth: .known(KnownConstraintValue(value: app.minimum.width, source: .userEdited)),
                .minHeight: .known(KnownConstraintValue(value: app.minimum.height, source: .userEdited))
            ]
            next[app.identity.storageKey] = AppConstraintRecord(
                identity: app.identity, displayName: app.name, bounds: bounds
            )
        }
        if next.count != recordsByKey.count { try saveManagementChanges(next) }
    }

    func setExcluded(_ excluded: Bool, for identity: AppConstraintIdentity) throws {
        guard var record = record(for: identity), (record.snapExcluded == true) != excluded else { return }
        record.snapExcluded = excluded ? true : nil
        record.updatedAt = Date()
        var next = recordsByKey
        next[identity.storageKey] = record
        try saveManagementChanges(next)
    }

    func setDisabled(_ disabled: Bool, input: SnapRestriction, for identity: AppConstraintIdentity) throws {
        guard var record = record(for: identity), record.snapExcluded != true else { return }
        var routes = record.disabledInputs ?? []
        if disabled { routes.insert(input) } else { routes.remove(input) }
        record.disabledInputs = routes.isEmpty ? nil : routes
        record.updatedAt = Date()
        var next = recordsByKey
        next[identity.storageKey] = record
        try saveManagementChanges(next)
    }

    func clearSizes(for identity: AppConstraintIdentity) throws {
        guard var record = record(for: identity) else { return }
        record.bounds.removeAll()
        record.candidateConflictBounds.removeAll()
        record.verificationRequiredBounds.removeAll()
        record.updatedAt = Date()
        var next = recordsByKey
        next[identity.storageKey] = record
        try saveManagementChanges(next)
    }

    func deleteApps(_ identities: Set<AppConstraintIdentity>) throws {
        var next = recordsByKey
        for id in identities { next.removeValue(forKey: id.storageKey) }
        try saveManagementChanges(next)
    }

    private func saveManagementChanges(_ next: [String: AppConstraintRecord]) throws {
        try store.saveRecords(Array(next.values))
        recordsByKey = next
        refreshExcludedIdentities()
        generation &+= 1
    }

    private func refreshExcludedIdentities() {
        restrictedInputs = Set(recordsByKey.values.flatMap { $0.disabledInputs ?? [] })
        excludedIdentities = Set(recordsByKey.values.compactMap { $0.snapExcluded == true ? $0.identity : nil })
    }

    @discardableResult
    func setKnownValue(
        _ value: CGFloat,
        for bound: AppConstraintBound,
        identity: AppConstraintIdentity,
        source: ConstraintKnownSource
    ) -> Bool {
        applyKnownValues(
            [bound: value],
            identity: identity,
            source: source
        )
    }

    @discardableResult
    func applyKnownValues(
        _ values: [AppConstraintBound: CGFloat],
        clearing clearedBounds: Set<AppConstraintBound> = [],
        identity: AppConstraintIdentity,
        source: ConstraintKnownSource
    ) -> Bool {
        guard var record = recordsByKey[identity.storageKey] else { return false }
        let validValues = values.filter { $0.value.isFinite && $0.value > 0 }
        guard validValues.count == values.count,
              Set(validValues.keys).isDisjoint(with: clearedBounds),
              !validValues.isEmpty || !clearedBounds.isEmpty else {
            return false
        }
        for bound in clearedBounds {
            record.bounds[bound] = .unknown
        }
        for (bound, value) in validValues {
            record.bounds[bound] = .known(KnownConstraintValue(
                value: value,
                source: source
            ))
        }
        guard record.hasValidKnownRanges else { return false }
        let affectedBounds = Set(validValues.keys).union(clearedBounds)
        for bound in affectedBounds {
            record.candidateConflictBounds.remove(bound)
            record.verificationRequiredBounds.remove(bound)
        }
        record.updatedAt = Date()
        commit(record)
        return true
    }

    func setBoundUnknown(
        _ bound: AppConstraintBound,
        identity: AppConstraintIdentity
    ) {
        guard var record = recordsByKey[identity.storageKey] else { return }
        record.bounds[bound] = .unknown
        record.candidateConflictBounds.remove(bound)
        record.verificationRequiredBounds.remove(bound)
        record.updatedAt = Date()
        commit(record)
    }

    func updateDormant(
        _ dormant: Bool,
        identity: AppConstraintIdentity
    ) {
        guard var record = recordsByKey[identity.storageKey],
              record.dormant != dormant else { return }
        record.dormant = dormant
        record.updatedAt = Date()
        commit(record)
    }

    /// Runtime observation of the exact persistent identity silently
    /// reactivates an existing record, but never creates a record merely
    /// because an application window was seen.
    func markObservedPresent(
        identity: AppConstraintIdentity,
        displayName: String
    ) {
        guard var record = recordsByKey[identity.storageKey] else { return }
        guard record.dormant || record.displayName != displayName else { return }
        record.dormant = false
        record.displayName = displayName
        record.updatedAt = Date()
        commit(record)
    }

    @discardableResult
    func observeConfirmedRejection(
        _ rejection: ConfirmedConstraintRejection,
        popupEnabled: Bool
    ) -> ConstraintLearningDisposition {
        var record = ensureRecord(
            identity: rejection.identity,
            displayName: rejection.displayName
        )
        let bound = rejection.bound
        let accepted = rejection.acceptedValue

        switch record.state(for: bound) {
        case .known(let known):
            let oldValue = CGFloat(known.value)
            let isStricter = bound.isMinimum
                ? accepted > oldValue + rejection.measurementEpsilon
                : accepted < oldValue - rejection.measurementEpsilon
            guard isStricter else { return .ignored }
            record.verificationRequiredBounds.insert(bound)
            record.updatedAt = Date()
            commit(record)
            return .contradiction

        case .unknown:
            record.bounds[bound] = .candidate(ConstraintCandidate(value: accepted))
            let opposite: AppConstraintBound
            switch bound {
            case .minWidth: opposite = .maxWidth
            case .maxWidth: opposite = .minWidth
            case .minHeight: opposite = .maxHeight
            case .maxHeight: opposite = .minHeight
            }
            let peer = record.state(for: opposite)
            if let limit = peer.knownValue ?? peer.candidateValue,
               bound.isMinimum ? accepted > limit : accepted < limit {
                record.candidateConflictBounds.insert(bound)
                record.verificationRequiredBounds.insert(bound)
                if case .candidate = peer {
                    record.candidateConflictBounds.insert(opposite)
                    record.verificationRequiredBounds.insert(opposite)
                }
                record.updatedAt = Date()
                commit(record)
                return .conflict
            }
            record.updatedAt = Date()
            commit(record)
            return popupEnabled ? .requestMeasurement : .pendingCandidate

        case .candidate(var candidate):
            let candidateValue = CGFloat(candidate.value)
            if abs(candidateValue - accepted) <= rejection.measurementEpsilon {
                if candidate.observations < Int.max { candidate.observations += 1 }
                candidate.lastObservedAt = Date()
                candidate.value = Double(bound.isMinimum
                    ? max(candidateValue, accepted)
                    : min(candidateValue, accepted))
                record.bounds[bound] = .candidate(candidate)
                if record.candidateConflictBounds.contains(bound) || record.verificationRequiredBounds.contains(bound) {
                    record.updatedAt = Date()
                    commit(record)
                    return .conflict
                }
                if candidate.observations >= 2 {
                    var trial = record
                    trial.bounds[bound] = .known(KnownConstraintValue(
                        value: CGFloat(candidate.value),
                        source: .learnedRejection
                    ))
                    if trial.hasValidKnownRanges {
                        trial.candidateConflictBounds.remove(bound)
                        trial.verificationRequiredBounds.remove(bound)
                        trial.updatedAt = Date()
                        commit(trial)
                        return .learnedKnown
                    }
                    record.candidateConflictBounds.insert(bound)
                    record.verificationRequiredBounds.insert(bound)
                }
                record.updatedAt = Date()
                commit(record)
                return record.candidateConflictBounds.contains(bound) ? .conflict : .pendingCandidate
            }

            record.candidateConflictBounds.insert(bound)
            record.verificationRequiredBounds.insert(bound)
            record.updatedAt = Date()
            commit(record)
            return .conflict
        }
    }

    @discardableResult
    func applyExplicitMeasurement(
        _ values: [AppConstraintBound: CGFloat],
        identity: AppConstraintIdentity,
        displayName: String
    ) -> Set<AppConstraintBound> {
        var record = ensureRecord(identity: identity, displayName: displayName)
        var applied = Set<AppConstraintBound>()

        // Width and height are independent. Validate each dimension as one
        // atomic unit so an inconsistent measurement cannot invalidate the
        // whole persistent record, while a confirmed orthogonal dimension can
        // still be retained safely.
        let dimensions: [[AppConstraintBound]] = [
            [.minWidth, .maxWidth],
            [.minHeight, .maxHeight]
        ]
        for dimension in dimensions {
            let updates = dimension.compactMap { bound -> (AppConstraintBound, CGFloat)? in
                guard let value = values[bound], value.isFinite, value > 0 else {
                    return nil
                }
                return (bound, value)
            }
            guard !updates.isEmpty else { continue }
            var trial = record
            for (bound, value) in updates {
                trial.bounds[bound] = .known(KnownConstraintValue(
                    value: value,
                    source: .explicitMeasurement
                ))
            }
            guard trial.hasValidKnownRanges else {
                record.verificationRequiredBounds.formUnion(updates.map(\.0))
                continue
            }
            record = trial
            for (bound, _) in updates {
                applied.insert(bound)
                record.candidateConflictBounds.remove(bound)
                record.verificationRequiredBounds.remove(bound)
            }
        }
        record.updatedAt = Date()
        commit(record)
        return applied
    }

    private func commit(_ record: AppConstraintRecord) {
        recordsByKey[record.identity.storageKey] = record
        generation &+= 1
        persist()
    }

    private func persist() {
        do {
            try store.saveRecords(Array(recordsByKey.values))
        } catch {
            // Persistence failure must never change active geometry correctness.
            // Keep the validated in-memory state for this session; the next
            // meaningful state transition retries the atomic save.
        }
    }
}
