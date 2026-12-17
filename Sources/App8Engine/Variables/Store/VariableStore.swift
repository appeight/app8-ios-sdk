//
//  VariableStore.swift
//  App8Engine
//

import Foundation
import UIKit
import Combine

/// Main variable storage implementation with dependency tracking
@MainActor
public final class VariableStore: VariableStoreProtocol {
    private var variables: [String: Variable] = [:]
    private let parser = ExpressionParser()
    private let evaluator = ExpressionEvaluator()
    private let dependencyExtractor = DependencyExtractor()
    private var dependencyGraph = DependencyGraph()
    private var isUpdating = false

    private let anyVariableChangedSubject = PassthroughSubject<String, Never>()
    public var anyVariableChanged: AnyPublisher<String, Never> {
        anyVariableChangedSubject.eraseToAnyPublisher()
    }

    private var cancellables = Set<AnyCancellable>()

    /// Optional logger from owning context. Nil when constructed in tests without context.
    weak var logger: A8Log?

    /// Called after `resetToInitialValues` with the reset variable names
    /// (persisted variables clear their stored value here).
    var onResetToInitialValues: (([String]) -> Void)?

    public init() {}

    init(context: App8Context) {
        self.logger = context.logger
    }

    // MARK: - Variable Definition

    public func defineVariable(name: String, definition: VariableDefinition) throws {
        let variable = Variable(name: name, definition: definition)

        if variable.isComputed {
            guard let expression = variable.expression else {
                throw VariableError.invalidExpression("No expression provided for computed variable", underlying: NSError())
            }

            let node = try parser.parse(expression)
            let dependencies = dependencyExtractor.extractDependencies(from: node)

            try checkCircularDependency(name: name, dependencies: dependencies)

            for dependency in dependencies {
                dependencyGraph.addDependency(from: dependency, to: name)
            }

            try updateComputedVariable(variable: variable)
        } else if !definition.initialValueIsLiteral, let rawValue = definition.rawInitialValue as? String, rawValue.contains("{{") {
            // initialValue is an expression string — evaluate it against the current context
            do {
                let node = try parser.parse(rawValue)
                let context = VariableContext(store: self)
                if let evaluatedValue = try evaluator.evaluate(node, context: context) {
                    variable.setValueUnchecked(evaluatedValue)
                }
            } catch {
                // Never the raw "{{…}}" text (variables.md, Expressions that fail): the type's empty value.
                variable.setValueUnchecked(definition.type == .object ? nil : definition.type.defaultValue())
                logger?.warning("initialValue \(rawValue) for '\(name)' could not be resolved (\(error)); the variable starts empty")
            }
        }

        variable.valueChanged
            .sink { [weak self] _ in
                self?.anyVariableChangedSubject.send(name)
            }
            .store(in: &cancellables)

        variable.captureInitialValue()
        variables[name] = variable
    }

    // MARK: - Value Access

    public func getValue(name: String) -> Any? {
        return variables[name]?.value
    }

    public func setValue(name: String, value: Any?) throws {
        guard let variable = variables[name] else {
            throw VariableError.undefinedVariable(name)
        }

        try variable.setValue(value)

        if !isUpdating {
            try updateDependentVariables(changedVariable: name)
        }
    }

    public func setMultipleValues(_ updates: [String: Any?]) throws {
        // Validate names up front so an unknown variable rejects the whole batch
        // before anything is written.
        if let missing = updates.keys.first(where: { variables[$0] == nil }) {
            throw VariableError.undefinedVariable(missing)
        }

        var changedVariables: Set<String> = []

        // Write without triggering per-variable dependency updates, then resolve
        // dependents once. If a write throws midway, leave batch mode and still
        // recompute dependents of what was already written before rethrowing,
        // so the store is never stuck with `isUpdating == true`.
        isUpdating = true

        do {
            for (name, value) in updates {
                try variables[name]!.setValue(value)
                changedVariables.insert(name)
            }
        } catch {
            isUpdating = false
            try? updateDependentVariablesForMultiple(changedVariables: changedVariables)
            throw error
        }
        isUpdating = false
        try updateDependentVariablesForMultiple(changedVariables: changedVariables)
    }

    public func hasVariable(name: String) -> Bool {
        return variables[name] != nil
    }

    /// Clock tick: recompute everything that reads `now()` / `today()` and
    /// tell subscribers (child scopes forward it). Sent when a screen appears
    /// and on `timer` ticks; there is no continuous clock.
    func pulseClock(at date: Date = Date()) {
        // Readers of the time follow every pulse; readers of the day only a new day
        // (or time zone, or locale). Nothing is sent for a clock nobody has read.
        observeDayChanges()
        if ClockReads.time {
            let name = DependencyExtractor.clockDependency
            try? updateDependentVariables(changedVariable: name)
            anyVariableChangedSubject.send(name)
        }
        let day = ClockReads.dayKey(date)
        if day != lastDayKey {
            lastDayKey = day
            if ClockReads.day {
                let name = DependencyExtractor.dayDependency
                try? updateDependentVariables(changedVariable: name)
                anyVariableChangedSubject.send(name)
            }
        }
    }

    /// The day the values that read it were last computed for.
    private var lastDayKey = ClockReads.dayKey()
    /// A screen left open over midnight, or a new time zone: the app coming back to the
    /// front or the system's day change pulse the clock too.
    nonisolated(unsafe) private var clockObservers: [NSObjectProtocol] = []

    deinit { clockObservers.forEach { NotificationCenter.default.removeObserver($0) } }

    private func observeDayChanges() {
        guard clockObservers.isEmpty else { return }
        for name in [UIApplication.didBecomeActiveNotification, UIApplication.significantTimeChangeNotification, NSLocale.currentLocaleDidChangeNotification] {
            clockObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.pulseClock() }
            })
        }
    }

    public func setExternalValue(name: String, value: Any) {
        guard let variable = variables[name] else { return }
        do {
            try variable.setValue(value)
            if !isUpdating {
                try updateDependentVariables(changedVariable: name)
            }
        } catch {
            logger?.error("VariableStore.setExternalValue failed for '\(name)': \(error)")
        }
    }

    public func getAllValues() -> [String: Any?] {
        return variables.reduce(into: [:]) { result, pair in
            result[pair.key] = pair.value.value
        }
    }

    public func getAllVariables() -> [String: Variable] {
        return variables
    }

    public func getParentStore() -> VariableStoreProtocol? {
        return nil
    }

    // MARK: - Reset

    public func reset() {
        variables.removeAll()
        dependencyGraph.reset()
        cancellables.removeAll()
    }

    public func resetToInitialValues() {
        let names = variables.filter { !$0.value.isComputed }.map(\.key)
        isUpdating = true
        for name in names { variables[name]?.restoreInitialValue() }
        isUpdating = false
        do {
            try updateDependentVariablesForMultiple(changedVariables: Set(names))
        } catch {
            logger?.error("resetToInitialValues: failed to recompute dependents: \(error)")
        }
        onResetToInitialValues?(names)
    }

    // MARK: - Computed Variable Updates

    private func updateDependentVariables(changedVariable: String) throws {
        isUpdating = true
        defer { isUpdating = false }

        let dependentVariables = dependencyGraph.getDependents(of: changedVariable)
        let updateOrder = dependencyGraph.getUpdateOrder(for: dependentVariables)

        for variableName in updateOrder {
            if let variable = variables[variableName], variable.isComputed {
                try updateComputedVariable(variable: variable)
            }
        }
    }

    private func updateDependentVariablesForMultiple(changedVariables: Set<String>) throws {
        var allDependentVariables: Set<String> = []

        for changedVariable in changedVariables {
            let dependents = dependencyGraph.getDependents(of: changedVariable)
            allDependentVariables.formUnion(dependents)
        }

        let updateOrder = dependencyGraph.getUpdateOrder(for: allDependentVariables)

        for variableName in updateOrder {
            if let variable = variables[variableName], variable.isComputed {
                try updateComputedVariable(variable: variable)
            }
        }
    }

    private func updateComputedVariable(variable: Variable) throws {
        guard let expression = variable.expression else { return }

        do {
            let node = try parser.parse(expression)
            let dependencies = dependencyExtractor.extractDependencies(from: node)
            let context = VariableContext(store: self)
            let newValue = try evaluator.evaluate(node, context: context)

            variable.setComputedValue(newValue, dependencies: dependencies)
        } catch {
            throw VariableError.computationError(expression, underlying: error)
        }
    }

    // MARK: - Circular Dependency Check

    private func checkCircularDependency(name: String, dependencies: Set<String>) throws {
        var visited = Set<String>()
        var path: [String] = []

        func hasCircularDependency(_ varName: String) -> Bool {
            if path.contains(varName) {
                return true
            }

            if visited.contains(varName) {
                return false
            }

            visited.insert(varName)
            path.append(varName)

            if let variable = variables[varName], variable.isComputed {
                guard let expression = variable.expression else { return false }

                do {
                    let node = try parser.parse(expression)
                    let deps = dependencyExtractor.extractDependencies(from: node)

                    for dep in deps {
                        if hasCircularDependency(dep) {
                            return true
                        }
                    }
                } catch {
                    return false
                }
            }

            path.removeLast()
            return false
        }

        for dependency in dependencies {
            if dependency == name {
                throw VariableError.circularDependency([name])
            }

            path = [name]
            visited = []

            if hasCircularDependency(dependency) {
                throw VariableError.circularDependency(path)
            }
        }
    }
}
