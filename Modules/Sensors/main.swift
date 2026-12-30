//
//  main.swift
//  Sensors
//
//  Created by Serhiy Mytrovtsiy on 17/06/2020.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2020 Serhiy Mytrovtsiy. All rights reserved.
//

import Cocoa
import Kit

public class Sensors: Module {
    private var sensorsReader: SensorsReader?
    private let popupView: Popup
    private let settingsView: Settings
    private let portalView: Portal
    private let notificationsView: Notifications
    private let previewView: Preview
    private let fanBoost = FanBoost()
    
    private var fanValueState: FanValue {
        FanValue(rawValue: Store.shared.string(key: "\(self.config.name)_fanValue", defaultValue: "percentage")) ?? .percentage
    }
    
    private var selectedSensor: String
    
    public init() {
        self.settingsView = Settings(.sensors)
        self.popupView = Popup()
        self.portalView = Portal(.sensors)
        self.notificationsView = Notifications(.sensors)
        self.previewView = Preview(.sensors)
        self.selectedSensor = Store.shared.string(key: "\(ModuleType.sensors.stringValue)_sensor", defaultValue: "Average System Total")
        
        super.init(
            moduleType: .sensors,
            popup: self.popupView,
            settings: self.settingsView,
            portal: self.portalView,
            notifications: self.notificationsView,
            preview: self.previewView
        )
        guard self.available else { return }
        
        self.sensorsReader = SensorsReader(.sensors, history: true) { [weak self] value in
            self?.usageCallback(value)
        }
        
        self.settingsView.setList(self.sensorsReader?.list.sensors)
        self.popupView.setup(self.sensorsReader?.list.sensors)
        self.portalView.setup(self.sensorsReader?.list.sensors)
        self.notificationsView.setup(self.sensorsReader?.list.sensors)
        
        self.settingsView.callback = { [weak self] in
            self?.sensorsReader?.read()
        }
        self.settingsView.setInterval = { [weak self] value in
            self?.sensorsReader?.setInterval(value)
        }
        self.settingsView.HIDcallback = { [weak self] in
            DispatchQueue.global(qos: .background).async {
                self?.sensorsReader?.HIDCallback()
                DispatchQueue.main.async {
                    self?.popupView.setup(self?.sensorsReader?.list.sensors)
                    self?.portalView.setup(self?.sensorsReader?.list.sensors)
                    self?.settingsView.setList(self?.sensorsReader?.list.sensors)
                    self?.notificationsView.setup(self?.sensorsReader?.list.sensors)
                }
            }
        }
        self.settingsView.unknownCallback = { [weak self] in
            DispatchQueue.global(qos: .background).async {
                self?.sensorsReader?.unknownCallback()
                DispatchQueue.main.async {
                    self?.popupView.setup(self?.sensorsReader?.list.sensors)
                    self?.portalView.setup(self?.sensorsReader?.list.sensors)
                    self?.settingsView.setList(self?.sensorsReader?.list.sensors)
                    self?.notificationsView.setup(self?.sensorsReader?.list.sensors)
                }
            }
        }
        self.selectedSensor = Store.shared.string(key: "\(ModuleType.sensors.stringValue)_sensor", defaultValue: self.selectedSensor)
        self.settingsView.selectedHandler = { [weak self] value in
            self?.selectedSensor = value
            self?.sensorsReader?.read()
        }
        
        self.setReaders([self.sensorsReader])
    }
    
    public override func willTerminate() {
        self.fanBoost.release()
        guard SMCHelper.shared.isActive(), let reader = self.sensorsReader else { return }
        
        reader.list.sensors.filter({ $0 is Fan }).forEach { (s: Sensor_p) in
            if let f = s as? Fan, let mode = f.customMode {
                if !mode.isAutomatic {
                    SMCHelper.shared.setFanMode(f.id, mode: FanMode.automatic.rawValue)
                }
            }
        }
    }
    
    private func usageCallback(_ raw: Sensors_List?) {
        guard let value = raw, self.enabled else { return }
        
        self.popupView.usageCallback(value.sensors)
        self.previewView.usageCallback(value.previewSensors)
        self.portalView.usageCallback(value.sensors)
        self.notificationsView.usageCallback(value.sensors)
        self.fanBoost.update(value.sensors)
        
        let activeWidgets = self.menuBar.widgets.filter{ $0.isActive }
        // Keep reading while a fan is boosted, so the boost can follow the temperature down.
        self.sensorsReader?.sleepMode(state: !self.fanBoost.isActive && activeWidgets.contains(where: {$0.item is Label}) && activeWidgets.count == 1)
        
        activeWidgets.forEach { (w: SWidget) in
            switch w.item {
            case let widget as Mini:
                if let active = value.sensors.first(where: { $0.key == self.selectedSensor }) {
                    var value: Double = active.localValue/100
                    var unit: String = active.miniUnit
                    if let fan = active as? Fan, self.fanValueState == .percentage {
                        value = Double(fan.percentage)/100
                        unit = "%"
                    }
                    if value > 999 {
                        unit = ""
                    }
                    widget.setValue(value)
                    widget.setSuffix(unit)
                }
            case let widget as StackWidget:
                var list: [Stack_t] = []
                
                value.sensors.forEach { (s: Sensor_p) in
                    if s.state {
                        var value = s.formattedMiniValue
                        if let f = s as? Fan {
                            if self.fanValueState == .percentage {
                                value = "\(f.percentage)%"
                            }
                        }
                        list.append(Stack_t(key: s.key, value: value))
                    }
                }
                
                widget.setValues(list)
            case let widget as BarChart:
                var flatList: [[ColorValue]] = []
                value.sensors.filter{ $0 is Fan }.forEach { (s: Sensor_p) in
                    if s.state, let f = s as? Fan {
                        flatList.append([ColorValue(Double(f.percentage) / 100)])
                    }
                }
                widget.setValue(flatList)
            case let widget as IconWidget:
                widget.setValue(value.sensors.contains(where: { $0 is Fan && !$0.isComputed && $0.value > 0 }))
            default: break
            }
        }
    }
}

// MARK: - Gentle fan boost

internal let FanBoostSensors: [KeyValue_t] = [
    KeyValue_t(key: "Hottest CPU", value: "Hottest CPU"),
    KeyValue_t(key: "Average CPU", value: "Average CPU"),
    KeyValue_t(key: "Hottest GPU", value: "Hottest GPU"),
    KeyValue_t(key: "Hottest SOC", value: "Hottest SOC")
]
internal let FanBoostStartTemperatures: [KeyValue_t] = [55, 60, 65, 70, 75, 80, 85].map {
    KeyValue_t(key: "\($0)", value: "\($0) °C")
}
internal let FanBoostSteps: [KeyValue_t] = [5, 10, 15, 20].map {
    KeyValue_t(key: "\($0)", value: "+\($0)% every 5 °C")
}

/// Keeps macOS in charge of the fans while the chosen sensor is cool, and adds a
/// little extra speed once it passes the start temperature.
///
/// - Below the start temperature nothing is touched: the fans stay in Automatic.
/// - At the start temperature the fan is switched to forced mode at the speed macOS
///   was already running, plus one step. Every further 5 °C adds another step.
/// - When the sensor falls 5 °C below the start temperature, the fan is handed back
///   to Automatic.
/// - Only fans the user left in Automatic are boosted. Manual, off and full speed
///   are never overridden.
/// - The fans go back to Automatic when the feature is turned off, the sensor can't
///   be read, the helper isn't connected, the Mac goes to sleep or Stats quits.
internal class FanBoost: NSObject {
    static let stateKey = "Sensors_fanBoost"
    static let sensorKey = "Sensors_fanBoost_sensor"
    static let startKey = "Sensors_fanBoost_start"
    static let stepKey = "Sensors_fanBoost_step"
    
    static let defaultSensor = "Hottest CPU"
    static let defaultStart = 70
    static let defaultStep = 10
    
    /// °C below the start temperature before the fan is handed back to macOS.
    private let hysteresis: Double = 5
    /// °C covered by one boost step.
    private let band: Double = 5
    /// Seconds between re-sending the forced mode and speed while boosting, in case
    /// something else (macOS or another app) took the fan back.
    private let reassertInterval: TimeInterval = 60
    /// Seconds without a new reading before the fans are handed back, for example when
    /// the Sensors module is turned off and its reader stops. Longer than the slowest
    /// update interval (60 s).
    private let staleAfter: TimeInterval = 150
    
    private struct Boosted {
        let baseline: Double
        var speed: Int
        var lastWrite: Date
    }
    
    private let queue = DispatchQueue(label: "eu.exelban.Stats.Sensors.FanBoost")
    private var boosted: [Int: Boosted] = [:]
    /// True when every fan was left in Automatic by the user at the last reading.
    private var allFansAutomatic: Bool = true
    private var lastUpdate: Date = Date()
    private var watchdog: DispatchSourceTimer? = nil
    
    private var enabled: Bool { Store.shared.bool(key: Self.stateKey, defaultValue: false) }
    private var sensorName: String { Store.shared.string(key: Self.sensorKey, defaultValue: Self.defaultSensor) }
    private var start: Double { Double(Store.shared.int(key: Self.startKey, defaultValue: Self.defaultStart)) }
    private var step: Double { Double(Store.shared.int(key: Self.stepKey, defaultValue: Self.defaultStep)) }
    
    /// True while at least one fan is being boosted.
    public var isActive: Bool {
        self.queue.sync { !self.boosted.isEmpty }
    }
    
    override init() {
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(self.willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(self.userChangedMode), name: .checkFanModes, object: nil)
        
        let timer = DispatchSource.makeTimerSource(queue: self.queue)
        timer.schedule(deadline: .now() + 30, repeating: 30)
        timer.setEventHandler { [weak self] in
            guard let self, !self.boosted.isEmpty else { return }
            if Date().timeIntervalSince(self.lastUpdate) > self.staleAfter {
                self.releaseAll()
            }
        }
        timer.resume()
        self.watchdog = timer
    }
    
    deinit {
        self.watchdog?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }
    
    /// Called with every new reading from the sensors reader.
    public func update(_ sensors: [Sensor_p]) {
        self.queue.async { [weak self] in
            self?.evaluate(sensors)
        }
    }
    
    /// Hands every boosted fan back to Automatic right away. Used when Stats quits.
    public func release() {
        self.queue.sync {
            self.releaseAll()
        }
    }
    
    @objc private func willSleep() {
        self.queue.async { [weak self] in
            self?.releaseAll()
        }
    }
    
    /// The user pressed Automatic in the popup, which hands the fans back to macOS.
    /// Forget the boost so it starts again from the speed macOS picks.
    @objc private func userChangedMode() {
        self.queue.async { [weak self] in
            self?.boosted.removeAll()
        }
    }
    
    private func evaluate(_ sensors: [Sensor_p]) {
        self.lastUpdate = Date()
        guard self.enabled, SMCHelper.shared.isActive() else {
            self.releaseAll()
            return
        }
        
        let name = self.sensorName
        guard let temperature = sensors.first(where: { $0.key == name && $0.type == .temperature })?.value,
              temperature > 0 else {
            self.releaseAll()
            return
        }
        
        let start = self.start
        let step = self.step
        let fans = sensors.compactMap { $0 as? Fan }.filter { !$0.isComputed && $0.id >= 0 && $0.maxSpeed > $0.minSpeed }
        let now = Date()
        self.allFansAutomatic = fans.allSatisfy { ($0.customMode ?? .automatic).isAutomatic }
        
        for fan in fans {
            let userMode = fan.customMode ?? .automatic
            guard userMode.isAutomatic else {
                // The user picked Manual, off or full speed: that wins, so stop tracking the fan
                // without touching it.
                self.boosted[fan.id] = nil
                continue
            }
            
            if var current = self.boosted[fan.id] {
                if temperature <= start - self.hysteresis {
                    self.handBack(fan.id)
                    continue
                }
                
                let target = self.targetSpeed(fan, baseline: current.baseline, temperature: temperature, start: start, step: step)
                if target != current.speed || now.timeIntervalSince(current.lastWrite) >= self.reassertInterval {
                    let reassert = target == current.speed
                    self.smc {
                        if reassert {
                            SMCHelper.shared.setFanMode(fan.id, mode: FanMode.forced.rawValue)
                        }
                        SMCHelper.shared.setFanSpeed(fan.id, speed: target)
                    }
                    current.speed = target
                    current.lastWrite = now
                    self.boosted[fan.id] = current
                }
            } else if temperature >= start {
                // Start from what macOS is running right now, so the boost only ever adds speed.
                let baseline = min(max(fan.value, fan.minSpeed), fan.maxSpeed)
                let target = self.targetSpeed(fan, baseline: baseline, temperature: temperature, start: start, step: step)
                self.smc {
                    SMCHelper.shared.setFanMode(fan.id, mode: FanMode.forced.rawValue)
                    SMCHelper.shared.setFanSpeed(fan.id, speed: target)
                }
                self.boosted[fan.id] = Boosted(baseline: baseline, speed: target, lastWrite: now)
            }
        }
        
        let ids = Set(fans.map { $0.id })
        self.boosted.keys.filter { !ids.contains($0) }.forEach { self.boosted[$0] = nil }
    }
    
    /// Baseline plus one step at the start temperature, and one more step for every
    /// further 5 °C, capped at the fan's maximum. While cooling inside the hysteresis
    /// band it keeps the first step, so the fan never drops below where it started.
    private func targetSpeed(_ fan: Fan, baseline: Double, temperature: Double, start: Double, step: Double) -> Int {
        let steps = max(1, Int(floor((temperature - start) / self.band)) + 1)
        let extra = (fan.maxSpeed - fan.minSpeed) * (step / 100) * Double(steps)
        return Int(min(baseline + extra, fan.maxSpeed))
    }
    
    private func handBack(_ id: Int) {
        self.boosted[id] = nil
        let reset = self.boosted.isEmpty && self.allFansAutomatic
        self.smc {
            SMCHelper.shared.setFanMode(id, mode: FanMode.automatic.rawValue)
            if reset { self.resetFanControl() }
        }
    }
    
    private func releaseAll() {
        guard !self.boosted.isEmpty else { return }
        let ids = Array(self.boosted.keys)
        let reset = self.allFansAutomatic
        self.boosted.removeAll()
        self.smc {
            ids.forEach { SMCHelper.shared.setFanMode($0, mode: FanMode.automatic.rawValue) }
            if reset { self.resetFanControl() }
        }
    }
    
    /// Same as the popup does when every fan is back on Automatic: on Apple Silicon this
    /// clears the unlock flag so macOS fully takes the fans back. Skipped while the user
    /// keeps any fan on Manual, off or full speed, because it would undo that choice.
    private func resetFanControl() {
        #if arch(arm64)
        SMCHelper.shared.resetFanControl()
        #endif
    }
    
    /// The popup talks to the helper from the main thread, so do the same here.
    private func smc(_ work: @escaping () -> Void) {
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }
}
