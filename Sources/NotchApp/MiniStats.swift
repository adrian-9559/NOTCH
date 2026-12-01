#if os(macOS)
import AppKit
import Combine
import Darwin
import NotchCore
import SwiftUI

// MARK: - Stats estilo Lumio: anillos simples, "what loads the mac",
// agent servers con Open/Stop y huella propia. Sin permisos.

// MARK: - Diálogos del sistema

/// El panel del notch vive en nivel `screenSaver` y taparía los
/// avisos del sistema (papelera, borrado definitivo, terminar
/// proceso): antes de mostrar uno, el panel se retira.
extension Notification.Name {
    static let notchHidePanel = Notification.Name("notchHidePanel")
}

func notchHidePanelForDialog() {
    NotificationCenter.default.post(name: .notchHidePanel, object: nil)
}

// MARK: - Datos

struct ProcTop {
    var name: String
    var pct: Double // % de capacidad total (ps/núcleos)
    var pid: Int32 = 0
    var memMB: Double = 0
    var user: String = ""
    var etime: String = ""
}

struct BatteryDetails {
    var healthPct: Double = 100
    var cycles: Int = 0
    var watts: Double = 0 // + cargando, - descargando
    var minutesLeft: Int = 0
    var charging: Bool = false
    /// Tiempo estimado por capacidad/potencia (macOS da 0 al estar llena).
    var estimated: Bool = false
}

struct AgentServer {
    var port: Int
    var proc: String
    var pid: Int32
    var agent: String?
}

struct MacPanelSnapshot {
    var cpuUser = 0.0, cpuSys = 0.0
    var memUsedGB = 0.0, memTotalGB = 0.0
    var memFreeFrac = 0.0
    var swapUsedGB = 0.0
    var battery: Int?
    var onAC = false
    var load1 = 0.0, load5 = 0.0, load15 = 0.0
    var tops: [ProcTop] = []
    var servers: [AgentServer] = []
    var selfCpu = 0.0, selfMB = 0.0
    var chip = ""
    var eCores = 0, pCores = 0
    var batt = BatteryDetails()
    /// Disco: usado/total del volumen raíz (GB decimales).
    var diskUsedGB = 0.0
    var diskTotalGB = 0.0
    /// Unidades externas conectadas (USB, SSD, tarjetas…).
    var externalDrives: [ExternalDrive] = []
}

/// Una unidad de almacenamiento externa conectada en este momento.
struct ExternalDrive: Identifiable {
    /// Ruta de montaje: única aunque dos unidades tengan el mismo nombre.
    let id: String
    let name: String
    let totalGB: Double
    let usedGB: Double
}

enum MacPanelReader {
    /// Fijo una vez (chip, núcleos).
    static func machineInfo() -> (chip: String, memGB: Double, e: Int, p: Int) {
        let chip = sysctlString("machdep.cpu.brand_string") ?? "Apple"
        var total = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        total = (total * 10).rounded() / 10
        let e = Int(sysctlInt("hw.perflevel1.physicalcpu") ?? 0)
        let p = Int(sysctlInt("hw.perflevel0.physicalcpu") ?? 0)
        return (chip, total, e, p)
    }

    /// Últimos ticks para la CPU por deltas (los ticks de mach son
    /// acumulados desde el arranque: sin deltas sale la media de toda
    /// la sesión, no el uso actual).
    private static var lastTicks: (u: Double, s: Double, idle: Double, nice: Double)?

    /// Barato (mach + batería + carga): cada 2 s en main.
    static func readLight(into s: inout MacPanelSnapshot) {
        var cpu = host_cpu_load_info_data_t()
        var cpuCount = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        if withUnsafeMutablePointer(to: &cpu, {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(cpuCount)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &cpuCount)
            }
        }) == KERN_SUCCESS {
            let cur = (u: Double(cpu.cpu_ticks.0), s: Double(cpu.cpu_ticks.1),
                       idle: Double(cpu.cpu_ticks.2), nice: Double(cpu.cpu_ticks.3))
            if let last = lastTicks {
                let du = max(0, cur.u - last.u), ds = max(0, cur.s - last.s)
                let di = max(0, cur.idle - last.idle), dn = max(0, cur.nice - last.nice)
                let total = max(1, du + ds + di + dn)
                s.cpuUser = du / total * 100
                s.cpuSys = ds / total * 100
            }
            lastTicks = cur
        }
        var vm = vm_statistics64_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        if withUnsafeMutablePointer(to: &vm, {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &vmCount)
            }
        }) == KERN_SUCCESS {
            var pageSize: vm_size_t = 0
            host_page_size(mach_host_self(), &pageSize)
            let pg = Double(pageSize)
            let used = Double(vm.active_count + vm.wire_count + vm.compressor_page_count) * pg
            let free = Double(vm.free_count + vm.inactive_count) * pg
            let total = Double(ProcessInfo.processInfo.physicalMemory)
            s.memUsedGB = used / 1_073_741_824
            s.memTotalGB = total / 1_073_741_824
            s.memFreeFrac = free / max(1, total)
        }
        var l = [0.0, 0.0, 0.0]
        if getloadavg(&l, 3) == 3 { s.load1 = l[0]; s.load5 = l[1]; s.load15 = l[2] }
        s.battery = BatteryInfo.level()
        s.onAC = BatteryInfo.onAC()
        // Disco (statfs del volumen raíz): barato, sin proceso nuevo.
        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: "/"),
           let total = attrs[.systemSize] as? Int64,
           let free = attrs[.systemFreeSize] as? Int64,
           total > 0 {
            s.diskTotalGB = Double(total) / 1_000_000_000
            s.diskUsedGB = Double(total - free) / 1_000_000_000
        }
        s.externalDrives = readExternalDrives()
    }

    /// Unidades externas conectadas (USB, SSD externo, tarjeta…).
    ///
    /// No se consulta en cada refresco (se hace cada 2 s en main): se
    /// memoriza 10 s, muchísimo más rápido de lo que tarda un enchufe.
    private static var drivesAt = Date.distantPast
    private static var drivesCache: [ExternalDrive] = []
    /// Rutas que `diskutil` confirmó como hardware de verdad (no
    /// imágenes de disco). Se recalcula SOLO cuando cambia el conjunto
    /// de volúmenes montados, no en cada refresco.
    private static var knownHardware = Set<String>()
    private static var knownVolumesSig = ""

    static func readExternalDrives() -> [ExternalDrive] {
        guard Date().timeIntervalSince(drivesAt) > 10 else { return drivesCache }
        drivesAt = Date()
        let keys: Set<URLResourceKey> = [
            .volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
            .volumeIsInternalKey, .volumeIsRemovableKey
        ]
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]
        ) else { return drivesCache }

        // Candidatos: SOLO bajo /Volumes, que es donde se montan tanto
        // los discos físicos como los .dmg (el resto de volúmenes
        // montados son del sistema y ya se descartan por ser internos).
        // `volumeIsExternal` no existe en Foundation: lo que hay es
        // `volumeIsInternal` (true solo en el disco de fábrica).
        var candidates: [(url: URL, values: URLResourceValues)] = []
        for u in urls where u.path.hasPrefix("/Volumes/") {
            guard let rv = try? u.resourceValues(forKeys: keys) else { continue }
            guard rv.volumeIsInternal != true else { continue }
            guard rv.volumeIsRemovable == true || rv.volumeIsInternal == false else { continue }
            candidates.append((u, rv))
        }

        // ¿Cuáles son hardware y cuáles un .dmg montado? Solo se le
        // pregunta a diskutil cuando el conjunto CAMBIA. Ojo: el plist
        // NO trae la clave `Virtual` — lo que distingue una imagen de
        // disco es `BusProtocol = "Disk Image"` (el hardware real
        // reporta "USB", "Thunderbolt", "Secure Digital"…). Si
        // diskutil falla se da por bueno el volumen: mejor mostrar de
        // más que no mostrar nada.
        let sig = candidates.map(\.url.path).sorted().joined(separator: "|")
        if sig != knownVolumesSig {
            knownVolumesSig = sig
            var real = Set<String>()
            for c in candidates {
                let isImage: Bool = {
                    guard let out = runCapture("/usr/sbin/diskutil", ["info", "-plist", c.url.path]),
                          let data = out.data(using: .utf8),
                          let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
                    else { return false }
                    let proto = (plist["BusProtocol"] as? String) ?? ""
                    return proto.localizedCaseInsensitiveContains("image")
                }()
                if !isImage { real.insert(c.url.path) }
            }
            knownHardware = real
        }

        // Capacidades: barato, se refresca siempre.
        var out: [ExternalDrive] = []
        for c in candidates where knownHardware.contains(c.url.path) {
            guard let total = c.values.volumeTotalCapacity, total > 0 else { continue }
            let free = c.values.volumeAvailableCapacity ?? 0
            out.append(ExternalDrive(
                id: c.url.path,
                name: c.values.volumeName ?? c.url.lastPathComponent,
                totalGB: Double(total) / 1_000_000_000,
                usedGB: Double(max(0, total - free)) / 1_000_000_000
            ))
        }
        // Orden estable para que la lista no salte al refrescar.
        out.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        drivesCache = out
        return out
    }

    /// Caro (ps, lsof, swap, huella): cada 6 s en background.
    static func readHeavy(into s: inout MacPanelSnapshot, agentPids: [Int32: String]) {
        let ncpu = max(1, Double(ProcessInfo.processInfo.activeProcessorCount))
        // Top procesos por CPU (con PID, MEM, usuario y tiempo).
        if let out = run("/bin/ps", ["-Ao", "pcpu,rss,pid,user,etime,comm", "-r", "-c"]) {
            var tops: [ProcTop] = []
            for line in out.split(separator: "\n").dropFirst().prefix(8) {
                let parts = line.split(separator: " ", omittingEmptySubsequences: true)
                guard parts.count >= 6, let raw = num(parts[0]) else { continue }
                let name = String(parts[5]).trimmingCharacters(in: .whitespacesAndNewlines)
                if name == "ps" || name.hasSuffix("(NOTCH)") { continue }
                let memKB = Double(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                tops.append(ProcTop(
                    name: shortProc(name), pct: raw / ncpu,
                    pid: Int32(parts[2]) ?? 0, memMB: memKB / 1024,
                    user: String(parts[3]), etime: String(parts[4])
                ))
                if tops.count == 8 { break }
            }
            s.tops = tops
        }
        // Servidores (puertos en escucha) mapeados a agentes por subárbol.
        s.servers = listenServers(agentPids: agentPids)
        // Swap usada ("used = 17474,06M"; coma o punto según locale).
        if let out = run("/usr/sbin/sysctl", ["-n", "vm.swapusage"]) {
            // "total = 18432,00M used = 17474,06M ..." (coma según locale).
            if let r = out.range(of: #"used\s*=\s*([\d,\.]+)M"#, options: .regularExpression) {
                var num = out[r].replacingOccurrences(of: "used", with: "")
                    .replacingOccurrences(of: "=", with: "")
                    .replacingOccurrences(of: "M", with: "")
                    .trimmingCharacters(in: .whitespaces)
                if num.contains(",") { num = num.replacingOccurrences(of: ".", with: "") }
                s.swapUsedGB = (Double(num.replacingOccurrences(of: ",", with: ".")) ?? 0) / 1024
            }
        }
        // Huella propia.
        let pid = ProcessInfo.processInfo.processIdentifier
        if let out = run("/bin/ps", ["-p", "\(pid)", "-o", "%cpu=,rss="]) {
            let parts = out.split(separator: " ", omittingEmptySubsequences: true)
            if parts.count >= 2, let cpu = num(parts[0]) {
                s.selfCpu = cpu
                s.selfMB = (Double(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0) / 1024
            }
        }
        // Batería extendida (ioreg, sin sudo).
        s.batt = readBattery()
    }

    /// Salud, ciclos, potencia, tiempo restante y estado de la batería.
    /// Si macOS no da tiempo (0 al estar casi llena), se estima con la
    /// capacidad restante y la potencia actual.
    /// La salud sale de system_profiler (lo mismo que enseña Ajustes);
    /// se cachea 15 min porque es lento y casi no cambia.
    private static var cachedHealth: (value: Double, at: Date)?

    static func readBattery() -> BatteryDetails {
        var b = BatteryDetails()
        guard let out = run("/usr/sbin/ioreg", ["-rn", "AppleSmartBattery"]) else { return b }
        func num1(_ pattern: String) -> Double? {
            guard let r = out.range(of: pattern, options: .regularExpression) else { return nil }
            let digits = out[r].replacingOccurrences(of: "[^0-9-]", with: "", options: .regularExpression)
            return Double(digits)
        }
        let full = num1(#""FullChargeCapacity"=(\d+)"#) ?? 0
        if let design = num1(#""DesignCapacity"=(\d+)"#), design > 0, full > 0 {
            b.healthPct = full / design * 100
        } else {
            b.healthPct = 0 // sin dato: se muestra "—"
        }
        // system_profiler manda: es el % que enseña Ajustes del sistema.
        // (Ojo: usa NBSP antes del %, que \s no traga.)
        if let cached = cachedHealth, Date().timeIntervalSince(cached.at) < 900 {
            b.healthPct = cached.value
        } else if let profiler = run("/usr/sbin/system_profiler", ["SPPowerDataType"]),
                  let r = profiler.range(of: "Maximum Capacity:[^0-9]*([0-9]+)", options: .regularExpression),
                  let v = Double(profiler[r].replacingOccurrences(of: "[^0-9]", with: "", options: .regularExpression)) {
            b.healthPct = v
            cachedHealth = (v, Date())
        }
        let remaining = num1(#""RemainingCapacity"=(\d+)"#) ?? 0
        b.cycles = Int(num1(#""CycleCount" = (\d+)"#) ?? 0)
        let amps = num1(#""Amperage" = (-?\d+)"#) ?? 0
        let volts = num1(#""Voltage" = (\d+)"#) ?? 0
        b.watts = amps * volts / 1_000_000
        // En batería ioreg a veces devuelve un crudo absurdo (acumulador
        // sin signo): fuera de rango = sin dato (se muestra "—").
        if abs(b.watts) > 500 { b.watts = 0 }
        b.minutesLeft = Int(num1(#""TimeRemaining" = (\d+)"#) ?? 0)
        b.charging = out.contains(#""IsCharging" = Yes"#)
        // Estima cuando macOS no informa (0 o absurdo).
        if (b.minutesLeft <= 0 || b.minutesLeft >= 60000), full > 0, remaining > 0, volts > 0 {
            let rateMA = abs(b.watts) * 1_000_000 / volts
            let deficit = b.charging ? max(0, full - remaining) : remaining
            if rateMA > 50, deficit > 0 {
                let mins = Int((deficit / rateMA * 60).rounded())
                if mins > 0, mins < 24 * 60 {
                    b.minutesLeft = mins
                    b.estimated = true
                }
            }
        }
        return b
    }

    // MARK: - servidores

    /// Puertos TCP en escucha de procesos de desarrollo, con el agente
    /// dueño si el proceso cuelga de su PID.
    static func listenServers(agentPids: [Int32: String]) -> [AgentServer] {
        guard let lsof = run("/usr/sbin/lsof", ["-iTCP", "-sTCP:LISTEN", "-P", "-n"]) else { return [] }
        // Árbol de procesos para mapear escuchas → agente.
        var children: [Int32: [Int32]] = [:]
        if let ps = run("/bin/ps", ["-Ao", "pid,ppid"]) {
            for line in ps.split(separator: "\n").dropFirst() {
                let p = line.split(separator: " ", omittingEmptySubsequences: true)
                guard p.count >= 2, let pid = Int32(p[0]), let ppid = Int32(p[1]) else { continue }
                children[ppid, default: []].append(pid)
            }
        }
        func subtree(_ pid: Int32) -> Set<Int32> {
            var seen: Set<Int32> = [pid]
            var stack = [pid]
            while let c = stack.popLast() {
                for k in children[c] ?? [] where !seen.contains(k) {
                    seen.insert(k); stack.append(k)
                }
            }
            return seen
        }
        let agentTrees = agentPids.mapValues { _ in Set<Int32>() }
        var trees: [String: Set<Int32>] = [:]
        for (pid, name) in agentPids { trees[name] = subtree(pid) }
        _ = agentTrees
        let devBins: Set<String> = ["node", "python", "php", "ruby", "go", "deno", "bun",
                                   "java", "nginx", "httpd", "caddy", "hugo", "vite", "next-server"]
        var seenPorts = Set<Int>()
        var out: [AgentServer] = []
        for line in lsof.split(separator: "\n").dropFirst() {
            let p = line.split(separator: " ", omittingEmptySubsequences: true)
            guard p.count >= 9, let pid = Int32(p[1]) else { continue }
            let name = String(p[0])
            // NAME son dos tokens ("*:8000 (LISTEN)"): el puerto va en el que lleva ':'.
            guard let addr = p.dropFirst(8).first(where: { $0.contains(":") }),
                  let portStr = addr.split(separator: ":").last,
                  let port = Int(portStr), !seenPorts.contains(port) else { continue }
            let owner = trees.first { $0.value.contains(pid) }?.key
            let lower = name.lowercased()
            let isDev = devBins.contains(where: { lower.hasPrefix($0) })
            guard owner != nil || isDev else { continue }
            seenPorts.insert(port)
            out.append(AgentServer(port: port, proc: shortProc(name), pid: pid, agent: owner))
        }
        return out.sorted { $0.port < $1.port }
    }

    // MARK: - utilidades

    /// Número con coma o punto decimal y sin saltos de línea residuales.
    static func num(_ s: Substring) -> Double? {
        Double(s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
    }

    static func shortProc(_ name: String) -> String {
        var n = name
        if n.hasSuffix(".app") { n = String(n.dropLast(4)) }
        return String(n.prefix(28))
    }

    /// Lanza un binario y devuelve su salida (ver `runCapture`).
    static func run(_ path: String, _ args: [String]) -> String? {
        runCapture(path, args)
    }

    static func sysctlString(_ key: String) -> String? {
        run("/usr/sbin/sysctl", ["-n", key])?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func sysctlInt(_ key: String) -> Int64? {
        guard let s = sysctlString(key) else { return nil }
        return Int64(s)
    }

    static func openPort(_ port: Int) {
        if let url = URL(string: "http://localhost:\(port)") {
            NSWorkspace.shared.open(url)
        }
    }

    static func stopPid(_ pid: Int32) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/kill")
        p.arguments = ["\(pid)"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }
}

// MARK: - Semáforo compartido

/// Verde → ámbar → rojo según uso (batería: según lo que queda).
func severityColor(fraction: Double) -> Color {
    if fraction > 0.8 { return Color(hex: "E0574B") }
    if fraction > 0.5 { return Color(hex: "D9A514") }
    return Color(hex: "2F9E6E")
}

// MARK: - Pestaña Mac estilo Lumio

/// Altura natural de cada columna de la pareja (loads/servers).
private struct ColHeightKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        for (k, v) in nextValue() { value[k] = v }
    }
}

struct StatsView: View {
    var sessions: SessionStore
    @ObservedObject private var settings = NotchSettings.shared
    @ObservedObject private var history = HistoryStore.shared
    @State private var snap = MacPanelSnapshot()
    @State private var peakCpu: Double = 0
    @State private var peakAt = Date()
    @State private var chip = ""
    @State private var memGB: Double = 16
    @State private var eCores = 0
    @State private var pCores = 0
    /// Secciones plegadas (persisten): menos datos a la vista.
    @AppStorage("macFoldLoads") private var foldLoads = false
    @AppStorage("macFoldServers") private var foldServers = false
    @AppStorage("macFoldJunk") private var foldJunk = false
    @AppStorage("macFoldDay") private var foldDay = false
    /// Proceso desplegado (detalle + terminar).
    @State private var expandedPid: Int32 = 0
    @StateObject private var junk = JunkStore()
    /// Orden y búsqueda de la tabla de procesos.
    @State private var sortByCpu = true
    @State private var procQuery = ""
    /// Alturas naturales de las dos columnas (para igualarlas).
    @State private var naturalHeights: [String: CGFloat] = [:]
    /// "Ver más": expandir la pareja (más filas + altura libre).
    @State private var expandPair = false
    /// Sparklines de 90 s (una muestra por refresco ligero).
    @State private var cpuHist: [Double] = []
    @State private var memHist: [Double] = []
    private let light = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    private let heavy = Timer.publish(every: 6, on: .main, in: .common).autoconnect()

    private var cpuFrac: Double { min(1, (snap.cpuUser + snap.cpuSys) / 100) }
    /// Uso del disco raíz (0..1): lo lleva el semáforo de LIMPIEZA.
    private var diskFrac: Double {
        snap.diskTotalGB > 0 ? min(1, snap.diskUsedGB / snap.diskTotalGB) : 0
    }
    private var memFrac: Double {
        snap.memTotalGB > 0 ? min(1, snap.memUsedGB / snap.memTotalGB) : 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            measurementsCard
            // Arriba: la actividad de las últimas 24 h.
            foldCard(title: tr("mac.last24"), icon: "chart.bar.fill", folded: $foldDay) {
                DayChart(hours: history.last24h())
            }
            // Qué carga el Mac y los servidores: uno al lado del otro,
            // a la MISMA altura (la de la columna más baja) — pero solo
            // mientras las DOS estén desplegadas; con una plegada, la
            // otra va a su altura natural para que se vea entera.
            // Las cabeceras se ven siempre; «ver más» añade INFORMACIÓN
            // (más filas) y suelta el tope de altura.
            let loadsNat = naturalHeights["loads"] ?? 0
            let serversNat = naturalHeights["servers"] ?? 0
            HStack(alignment: .top, spacing: 10) {
                // Qué carga el Mac (plegable): tabla ordenable con buscador.
                foldCard(title: tr("mac.loads"), sub: "\(Int(totalCpu.rounded()))% total",
                         icon: "list.bullet.rectangle", folded: $foldLoads) {
                    // Filtros pegados al borde: CPU/MEM a la izquierda
                    // y buscador a todo el resto del ancho.
                    HStack(spacing: 6) {
                        NotchSegments(
                            selection: $sortByCpu,
                            options: [(true, "CPU"), (false, "MEM")],
                            color: settings.accent
                        )
                        NotchTextField(
                            placeholder: tr("mac.search"), text: $procQuery,
                            icon: "magnifyingglass",
                            color: settings.accent, font: .caption
                        )
                        .frame(maxWidth: .infinity)
                    }
                    if sortedProcs.isEmpty {
                        Text(tr("mac.noMatch")).font(.caption).foregroundStyle(.secondary)
                    } else {
                        // Ranking compacto con barra proporcional detrás:
                        // se entiende de un vistazo qué carga la máquina.
                        let maxMem = max(1, sortedProcs.map(\.memMB).max() ?? 1)
                        // Con «ver más» expandido: de6 a14 filas.
                        ForEach(sortedProcs.prefix(expandPair ? 14 : 6), id: \.pid) { t in
                            ProcRow(
                                t: t, color: procColor(t),
                                value: sortByCpu ? "\(Int(t.pct.rounded()))%" : memMBString(t.memMB),
                                fraction: CGFloat(min(1, sortByCpu
                                    ? t.pct / max(1, totalCpu)
                                    : t.memMB / maxMem)),
                                expanded: expandedPid == t.pid,
                                onToggle: { expandedPid = expandedPid == t.pid ? 0 : t.pid }
                            )
                        }
                    }
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.3)).frame(width: 9, height: 9)
                        Text(tr("mac.rest")).font(.notchMono(11)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                        Spacer()
                        Text(verbatim: "\(Int(loadRest.rounded()))%").font(.notchMono(11)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    // Detalle del proceso desplegado: para entender y optimizar.
                    if let t = snap.tops.first(where: { $0.pid == expandedPid }) {
                        HStack(spacing: 8) {
                            Text(verbatim: "PID \(t.pid) · \(Int(t.memMB.rounded())) MB · \(t.user) · \(t.etime)")
                                .font(.notchMono(10)).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            if t.pid > 500 {
                                Button(tr("mac.terminate")) { confirmStop(t) }
                                    .buttonStyle(NotchGhostButton(size: .mini))
                            }
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.05)))
                    }
                }
                .background(heightReporter("loads"))
                // Alineado arriba: con tope, el corte es SOLO por abajo
                // (si no, .frame centraba y la cabecera quedaba fuera).
                .frame(height: pairCap, alignment: .top)
                .clipped()
                .overlay(alignment: .bottom) {
                    pairMore(loadsNat, cap: pairCap, force: !expandPair && !foldLoads)
                }
                // Servidores de agentes (máx. 5 + resto, como Lumio).
                foldCard(
                    title: tr("mac.servers"),
                    sub: expandPair
                        ? (snap.servers.count > 10 ? "+\(snap.servers.count - 10)" : "")
                        : (snap.servers.count > 5 ? "+\(snap.servers.count - 5)" : ""),
                    icon: "network", folded: $foldServers
                ) {
                    if snap.servers.isEmpty {
                        Text(tr("mac.noServers")).font(.caption).foregroundStyle(.secondary)
                    } else {
                        // Con «ver más» expandido: de5 a10 servidores.
                        ForEach(snap.servers.prefix(expandPair ? 10 : 5), id: \.port) { sv in
                            HStack(spacing: 8) {
                                Image(systemName: "square").font(.system(size: 9)).foregroundStyle(.secondary)
                                // verbatim: si no, el Int se localiza ("24.282").
                                Text(verbatim: ":\(sv.port) \(sv.proc)").font(.notchMono(11)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.8)
                                Text(sv.agent.map { "\($0) · \(tr("mac.running"))" } ?? tr("mac.process")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Button(tr("mac.open")) { MacPanelReader.openPort(sv.port) }.buttonStyle(NotchGhostButton(size: .small, tint: Color(hex: "2F9E6E")))
                                Button(tr("mac.stop")) { MacPanelReader.stopPid(sv.pid); refreshHeavy() }.buttonStyle(NotchGhostButton(size: .small))
                            }
                            .font(.caption)
                        }
                    }
                }
                .background(heightReporter("servers"))
                .frame(height: pairCap, alignment: .top)
                .clipped()
                .overlay(alignment: .bottom) {
                    pairMore(serversNat, cap: pairCap, force: !expandPair && !foldServers)
                }
            }

            // Limpieza de datos temporales de agentes (solo parados).
            JunkSectionView(store: sessions, junk: junk, folded: $foldJunk,
                            diskFrac: diskFrac)
            Text(tr("mac.self", Int(snap.selfCpu.rounded()), Int(snap.selfMB.rounded())))
                .font(.notchMono(9)).foregroundStyle(Color.white.opacity(0.35))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(8)
        .onAppear {
            let info = MacPanelReader.machineInfo()
            chip = "\(info.chip) · \(String(format: "%.0f", info.memGB)) GB"
            memGB = info.memGB; eCores = info.e; pCores = info.p
            history.load()
            refreshLight()
            refreshHeavy()
            junk.scan()
        }
        .onReceive(light) { _ in refreshLight() }
        .onReceive(heavy) { _ in refreshHeavy() }
        // Al plegar cambia la altura natural: se vuelve a medir.
        .onChange(of: foldLoads) { _ in naturalHeights = [:] }
        .onChange(of: expandPair) { _ in naturalHeights = [:] }
        .onChange(of: foldServers) { _ in naturalHeights = [:] }
        .onPreferenceChange(ColHeightKey.self) { add in
            naturalHeights.merge(add) { old, new in max(old, new) }
            // Solo en transición: es la prueba de que con una de las
            // dos plegadas NO se aplica tope (cap=nil) y la otra se
            // despliega entera.
            let line = "loads=\(Int(naturalHeights["loads"] ?? -1)) "
                + "servers=\(Int(naturalHeights["servers"] ?? -1)) "
                + "cap=\(pairCap.map { String(Int($0)) } ?? "nil") "
                + "fold=(\(foldLoads),\(foldServers)) expand=\(expandPair)"
            if line != lastMedicLog {
                lastMedicLog = line
                fputs("NOTCH-MEDIC \(line)\n", stderr)
            }
        }
    }

    /// Último estado de la pareja logueado (para no repetirlo).
    @State private var lastMedicLog = ""

    /// Mide la altura natural de una columna (se queda con el máximo
    /// para que el tope no entre en bucle con la medida recortada).
    private func heightReporter(_ id: String) -> some View {
        GeometryReader { geo in
            Color.clear.preference(key: ColHeightKey.self, value: [id: geo.size.height])
        }
    }

    /// Tope de altura de la pareja loads/servers: solo con las DOS
    /// desplegadas. Con una plegada, recortar la otra a la altura de
    /// la plegada dejaba su contenido invisible («lo despliego y no
    /// se ve»), así que ahí cada columna va a su altura natural.
    private var pairCap: CGFloat? {
        let loadsNat = naturalHeights["loads"] ?? 0
        let serversNat = naturalHeights["servers"] ?? 0
        guard !expandPair, !foldLoads, !foldServers,
              loadsNat > 0, serversNat > 0 else { return nil }
        let lo = min(loadsNat, serversNat)
        return max(loadsNat, serversNat) > lo + 4 ? lo : nil
    }

    /// Botón flotante "Ver más" para la columna que desborda.
    @ViewBuilder
    private func pairMore(_ nat: CGFloat, cap: CGFloat?, force: Bool = false) -> some View {
        // `force`: la columna muestra el botón SIEMPRE que esté
        // plegada sin expandir (para ver más filas), aunque su
        // altura no desborde la pareja.
        if force || (cap.map { nat > $0 + 4 } ?? false) {
            VStack {
                Spacer(minLength: 0)
                Button {
                    withAnimation(.snappy(duration: 0.25)) { expandPair = true }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                        Text(tr("mac.verMas"))
                            .font(.notchMono(10))
                    }
                    .padding(.horizontal, 11).padding(.vertical, 5)
                    .background(Capsule().fill(Color.black.opacity(0.72)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(.bottom, 8)
            }
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - piezas

    /// Tarjeta plegable con cabecera clicable (icono + rótulo + dato).
    private func foldCard<Content: View>(
        title: String, sub: String = "", icon: String,
        folded: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        NotchCard {
            // Una sola vista (ver NotchCard): cabecera + contenido.
            // La cabecera SIEMPRE se ve (lo pidió el usuario); «ver
            // más» es lo que despliega información (más filas).
            VStack(alignment: .leading, spacing: 8) {
                foldHeader(title: title, sub: sub, icon: icon, folded: folded)
                if !folded.wrappedValue {
                    content()
                        .padding(.top, 8)
                }
            }
        }
    }

    /// Cabecera plegable de foldCard (icono + rótulo + dato + chevron).
    private func foldHeader(
        title: String, sub: String, icon: String, folded: Binding<Bool>
    ) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.18)) { folded.wrappedValue.toggle() }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .frame(width: 18, height: 18)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.white.opacity(0.10))
                    )
                Text(title.uppercased())
                    .font(.notchMono(10))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .kerning(1.2)
                if !sub.isEmpty {
                    Text(sub)
                        .font(.notchMono(10))
                        .foregroundStyle(Color.white.opacity(0.38))
                        .monospacedDigit()
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .rotationEffect(.degrees(folded.wrappedValue ? 0 : 90))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// Tarjeta de mediciones: tres mini-tarjetas (CPU, memoria y
    /// batería) con fondo propio y SIN separadores detrás: cada dato
    /// vive en su bloque, sin líneas de por medio.
    private var measurementsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            NotchTag(icon: "gauge.with.needle", text: tr("mac.measurements"),
                     color: Color(hex: "2F9E6E"), trailing: chip)
            HStack(alignment: .top, spacing: 8) {
                // Carril CPU (bloque propio, sin divisor). Altura fija
                // igual que el de memoria; la batería queda libre.
                VStack(spacing: 6) {
                    LaneGauge(value: "\(Int((snap.cpuUser + snap.cpuSys).rounded()))%",
                              fraction: cpuFrac, color: severityColor(fraction: cpuFrac))
                    Text("CPU").font(.notchMono(10)).foregroundStyle(Color.white.opacity(0.45))
                    Sparkline(values: cpuHist, color: severityColor(fraction: cpuFrac))
                    Spacer(minLength: 0)
                    Text("E \(eCores) · P \(pCores) · \(tr("mac.peak", Int(peakCpu.rounded())))")
                        .font(.notchMono(9)).foregroundStyle(Color.white.opacity(0.45))
                }
                .frame(height: 180)
                .frame(maxWidth: .infinity)
                .padding(10)
                .background(laneBg)
                // Carril memoria: misma altura que CPU.
                VStack(spacing: 6) {
                    LaneGauge(value: "\(Int((memFrac * 100).rounded()))%",
                              fraction: memFrac, color: severityColor(fraction: memFrac))
                    Text("MEMORY").font(.notchMono(10)).foregroundStyle(Color.white.opacity(0.45))
                    Sparkline(values: memHist, color: severityColor(fraction: memFrac))
                    Text(String(format: "%.1f of %.0f GB", snap.memUsedGB, snap.memTotalGB))
                        .font(.notchMono(9)).foregroundStyle(Color.white.opacity(0.45))
                    HStack(spacing: 4) {
                        Circle().fill(pressureColor).frame(width: 6, height: 6)
                        Text("\(pressureWord) · swap \(String(format: "%.0f", snap.swapUsedGB)) GB")
                            .font(.notchMono(9)).foregroundStyle(Color.white.opacity(0.45))
                    }
                }
                .frame(height: 180)
                .frame(maxWidth: .infinity)
                .padding(10)
                .background(laneBg)
                // Carril batería + almacenamiento: el conjunto se
                // iguala en alto a las otras dos columnas. CPU/MEMORY
                // son `frame(180)` + `padding(10)` = 200 pt, así que
                // el grupo también se fija en 200 y las dos tarjetas
                // lo reparten por igual (96 + 8 + 96). Sin esto su
                // contenido se desbordaba por debajo de los carriles.
                VStack(spacing: 8) {
                    batteryCard
                    storageCard
                }
                .frame(height: 200, alignment: .top)
                .frame(maxWidth: .infinity)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.058), Color.white.opacity(0.028)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(
                    LinearGradient(colors: [Color.white.opacity(0.13), Color.white.opacity(0.055)],
                                   startPoint: .top, endPoint: .bottom),
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(0.20), radius: 10, y: 5)
    }

    /// Fondo de carril: bloque propio (sin líneas separadoras).
    private var laneBg: some View {
        RoundedRectangle(cornerRadius: 11, style: .continuous)
            .fill(Color.white.opacity(0.04))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(Color.white.opacity(0.06), lineWidth: 1)
            )
    }

    private var pressureColor: Color {
        if snap.memFreeFrac > 0.25 { return Color(hex: "2F9E6E") }
        if snap.memFreeFrac > 0.12 { return Color(hex: "D9A514") }
        return Color(hex: "E0574B")
    }

    private func batteryColor(_ level: Int) -> Color {
        if snap.onAC { return Color(hex: "2F9E6E") }
        return severityColor(fraction: 1 - Double(level) / 100)
    }

    private var battStateWord: String {
        if snap.battery == nil { return "" }
        if (snap.battery ?? 0) >= 99 { return snap.onAC ? tr("mac.mains") : tr("mac.full") }
        return snap.onAC ? tr("mac.charging") : tr("mac.onBattery")
    }

    /// Tarjeta de batería: logo con carga y estado + rejilla de salud.
    /// Su altura es la mitad del grupo (96 pt = (200 − 8) / 2), la
    /// misma que la de almacenamiento: las dos mitades de la columna
    /// derecha tienen que medir lo mismo.
    private var batteryCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.5), lineWidth: 2)
                        .frame(width: 46, height: 23)
                    RoundedRectangle(cornerRadius: 1).fill(Color.white.opacity(0.5)).frame(width: 3, height: 9)
                        .offset(x: 47)
                    if let b = snap.battery {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(batteryColor(b))
                            .frame(width: max(4, 39 * CGFloat(b) / 100), height: 14)
                            .padding(.leading, 4)
                        if snap.onAC {
                            Image(systemName: "bolt.fill").font(.system(size: 10)).foregroundStyle(.black)
                                .padding(.leading, 10)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(snap.battery.map { "\($0)%" } ?? "—")
                        .font(.notchMono(17)).foregroundStyle(.white).monospacedDigit()
                    Text(battStateWord)
                        .font(.notchMono(10)).foregroundStyle(Color.white.opacity(0.5))
                }
                Spacer()
            }
            // Dos columnas: la batería deja de ser el bloque más alto
            // de la tarjeta (menos saturación, mismo dato).
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 2) {
                battCell(tr("mac.health"), battHealthText, battHealthColor)
                battCell(tr("mac.cycles"), snap.batt.cycles > 0 ? "\(snap.batt.cycles)" : "—", .white.opacity(0.85))
                battCell(tr("mac.power"), snap.batt.watts == 0 ? "—" : String(format: "%+.0f W", snap.batt.watts), .white.opacity(0.85))
                battCell(snap.onAC ? tr("mac.toFull") : tr("mac.left"), battTimeText, .white.opacity(0.85))
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        // Rellena su mitad del grupo: así las dos tarjetas de la
        // columna derecha miden exactamente lo mismo (96 pt) y su
        // fondo llega al fondo del grupo, a la altura de CPU/MEMORY.
        // El .frame va ANTES del .background para que el fondo se
        // estire; si no, el marco crece y el fondo se queda corto.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    private var pressureWord: String {
        if snap.memFreeFrac > 0.25 { return tr("mac.normal") }
        if snap.memFreeFrac > 0.12 { return tr("mac.tight") }
        return tr("mac.critical")
    }

    /// Tarjeta de almacenamiento (debajo de la batería): barra de uso
    /// del disco raíz + «usados de total». Mide lo mismo que la de
    /// batería (96 pt): las dos mitades de la columna derecha son
    /// idénticas en alto.
    private var storageCard: some View {
        let total = snap.diskTotalGB
        let used = snap.diskUsedGB
        let frac = total > 0 ? min(1, used / total) : 0
        let drives = snap.externalDrives
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "internaldrive")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.7))
                    .frame(width: 22, height: 22)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.white.opacity(0.07))
                    )
                Text(tr("mac.storage"))
                    .font(.notchMono(10))
                    .foregroundStyle(Color.white.opacity(0.45))
                    .kerning(1.2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Spacer()
                Text("\(Int((frac * 100).rounded()))%")
                    .font(.notchMono(13))
                    .foregroundStyle(severityColor(fraction: frac))
                    .monospacedDigit()
            }
            // Barra de uso, misma métrica que CPU/memoria.
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule()
                        .fill(severityColor(fraction: frac))
                        .frame(width: max(4, geo.size.width * frac))
                }
            }
            .frame(height: 5)
            Text(String(format: tr("mac.storageFmt"),
                        "\(fmtGB(used)) GB", "\(fmtGB(total)) GB"))
                .font(.notchMono(10))
                .foregroundStyle(Color.white.opacity(0.5))
                .monospacedDigit()
                .lineLimit(1)
            // Unidades externas conectadas: ocupan el hueco que sobra
            // debajo del disco raíz. Como máximo DOS filas, que es lo
            // que cabe en los 96 pt de la tarjeta; si hay más, la
            // segunda pasa a ser el contador para no desbordar.
            if !drives.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(drives.prefix(drives.count > 2 ? 1 : 2)) { d in
                        driveRow(d)
                    }
                    if drives.count > 2 {
                        Text(tr("mac.drivesMore", drives.count - 1))
                            .font(.notchMono(9))
                            .foregroundStyle(Color.white.opacity(0.35))
                            .lineLimit(1)
                    }
                }
                .padding(.top, 3)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        // Llena el resto de la columna. Sin esto, si el contenido
        // mide menos que los 200 pt del grupo, la tarjeta terminaba
        // POR ENCIMA del fondo de los carriles CPU/MEMORY y las tres
        // columnas no quedaban a la misma altura. Al ir antes del
        // .background, el fondo se estira hasta el fondo del grupo.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.white.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }

    /// Fila de una unidad externa: icono + nombre + usados/total.
    /// Una sola línea y con escalado: el hueco es de ~30 pt y no
    /// puede desbordar por debajo del borde de la tarjeta.
    private func driveRow(_ d: ExternalDrive) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "externaldrive")
                .font(.system(size: 8, weight: .medium))
                .foregroundStyle(Color(hex: "3E8BD8"))
            Text(d.name)
                .font(.notchMono(9))
                .foregroundStyle(Color.white.opacity(0.6))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 2)
            Text("\(fmtGB(d.usedGB))/\(fmtGB(d.totalGB)) GB")
                .font(.notchMono(9))
                .foregroundStyle(Color.white.opacity(0.45))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// GB con un decimal solo hace falta (p.ej. 412.3 GB).
    private func fmtGB(_ v: Double) -> String {
        if v >= 100 { return "\(Int(v.rounded()))" }
        return String(format: "%.1f", v)
    }

    private var memoryBar: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule()
                    .fill(severityColor(fraction: memFrac))
                    .frame(width: max(4, geo.size.width * memFrac))
            }
        }
        .frame(height: 6)
    }

    private var totalCpu: Double { (snap.cpuUser + snap.cpuSys) }

    private var loadRest: Double {
        let sum = sortedProcs.prefix(6).reduce(0) { $0 + $1.pct }
        return max(0, totalCpu - sum)
    }

    /// Tabla completa ordenable (CPU/MEM) con buscador.
    private var sortedProcs: [ProcTop] {
        let q = procQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = snap.tops.filter { q.isEmpty || $0.name.lowercased().contains(q) }
        if sortByCpu { return list.sorted { $0.pct > $1.pct } }
        return list.sorted { $0.memMB > $1.memMB }
    }

    private func procColor(_ t: ProcTop) -> Color {
        let i = sortedProcs.firstIndex { $0.pid == t.pid } ?? 0
        return [Color(hex: "2F9E6E"), Color(hex: "2F9E6E").opacity(0.65), Color(hex: "2F9E6E").opacity(0.4)][i % 3]
    }

    private func verbatimPct(_ v: Double) -> Text {
        Text(verbatim: "\(Int(v.rounded()))%")
    }

    private func memMBString(_ v: Double) -> String {
        v >= 1024 ? String(format: "%.1f GB", v / 1024) : "\(Int(v.rounded())) MB"
    }

    private func verbatimMB(_ v: Double) -> Text {
        Text(verbatim: memMBString(v))
    }

    /// Terminar con confirmación (solo PIDs de usuario, nunca sistema).
    private func confirmStop(_ t: ProcTop) {
        notchHidePanelForDialog()
        let a = NSAlert()
        a.messageText = tr("mac.termTitle", t.name)
        a.informativeText = tr("mac.termBody", Int32(t.pid), Int(t.memMB.rounded()))
        a.addButton(withTitle: tr("mac.termOk"))
        a.addButton(withTitle: tr("mac.cancel"))
        if a.runModal() == .alertFirstButtonReturn {
            MacPanelReader.stopPid(t.pid)
            refreshHeavy()
        }
    }

    // MARK: - batería extendida

    private var battHealthText: String {
        snap.batt.healthPct <= 0 ? "—" : "\(Int(snap.batt.healthPct.rounded()))%"
    }

    private var battHealthColor: Color {
        let h = snap.batt.healthPct
        if h <= 0 { return .white.opacity(0.35) }
        if h >= 80 { return Color(hex: "2F9E6E") }
        if h >= 60 { return Color(hex: "D9A514") }
        return Color(hex: "E0574B")
    }

    private var battTimeText: String {
        // Llena: no queda nada que llenar.
        if (snap.battery ?? 0) >= 99 { return "0" }
        let m = snap.batt.minutesLeft
        guard m > 0, m < 60000 else { return "—" }
        let t = String(format: "%dh %02dm", m / 60, m % 60)
        return snap.batt.estimated ? "~" + t : t
    }

    private func battCell(_ label: String, _ value: String, _ color: Color) -> some View {
        // Etiqueta y valor en la MISMA línea: la celda vive en la
        // mitad de la columna (96 pt de alto) y con dos líneas no
        // entraba. Se mantiene lineLimit(1) en los dos, así que la
        // palabra nunca se parte: si no cabe, se escala.
        HStack(spacing: 4) {
            Text(label)
                .font(.notchMono(9))
                .foregroundStyle(Color.white.opacity(0.45))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 2)
            Text(value)
                .font(.notchMono(11)).foregroundStyle(color).monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.05)))
    }

    // MARK: - refrescos

    private func refreshLight() {
        MacPanelReader.readLight(into: &snap)
        let total = snap.cpuUser + snap.cpuSys
        if Date().timeIntervalSince(peakAt) > 60 {
            peakCpu = total; peakAt = Date()
        } else {
            peakCpu = max(peakCpu, total)
        }
        cpuHist.append(total)
        memHist.append(snap.memTotalGB > 0 ? snap.memUsedGB / snap.memTotalGB * 100 : 0)
        if cpuHist.count > 45 { cpuHist.removeFirst(cpuHist.count - 45) }
        if memHist.count > 45 { memHist.removeFirst(memHist.count - 45) }
    }

    private func refreshHeavy() {
        var copy = snap
        let table: [Int32: String] = sessions.sessions.reduce(into: [:]) { d, s in
            if let p = s.pid { d[p] = s.agent.displayName }
        }
        DispatchQueue.global(qos: .utility).async {
            MacPanelReader.readHeavy(into: &copy, agentPids: table)
            DispatchQueue.main.async { self.snap = copy }
        }
    }
}

/// Barras de actividad por hora (últimas 24 h rodantes).
struct DayChart: View {
    var hours: [Int]
    @ObservedObject private var settings = NotchSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(hours.indices, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(settings.accent.opacity(hours[i] > 0 ? 0.85 : 0.18))
                        .frame(maxWidth: .infinity, minHeight: 4, maxHeight: barH(hours[i]))
                }
            }
            .frame(height: 44)
            HStack {
                ForEach([23, 18, 12, 6, 0], id: \.self) { back in
                    Text(hourLabel(back)).font(.notchMono(8)).foregroundStyle(Color.white.opacity(0.35))
                    if back != 0 { Spacer() }
                }
            }
        }
    }

    private func barH(_ v: Int) -> CGFloat {
        let peak = max(CGFloat(hours.max() ?? 1), 1)
        return max(4, 40 * CGFloat(v) / peak)
    }

    private func hourLabel(_ back: Int) -> String {
        // back = horas hacia atrás desde ahora (0 = hora actual).
        let d = Date().addingTimeInterval(-Double(back) * 3600)
        return NotchDateFmt.hourOnly.string(from: d) + "h"
    }
}

/// Fila de proceso: barra proporcional detrás (qué parte del total
/// consume) + valor + expansión al detalle.
struct ProcRow: View {
    var t: ProcTop
    var color: Color
    var value: String
    var fraction: CGFloat = 0
    var expanded: Bool
    var onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9)
                Text(t.name).font(.notchMono(11)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
                Spacer()
                Text(verbatim: value).font(.notchMono(11)).foregroundStyle(.white.opacity(0.7)).monospacedDigit()
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.3))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(expanded ? 0.07 : 0.03))
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(color.opacity(0.18))
                            .frame(width: max(8, geo.size.width * fraction))
                    }
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("mac.detail", t.name))
        .help(tr("mac.detail", t.name))
    }
}

/// Minigráfica de 90 s (una muestra por refresco ligero).
struct Sparkline: View {
    var values: [Double]
    var color: Color

    var body: some View {
        GeometryReader { geo in
            if values.count > 1 {
                let peak = max(values.max() ?? 1, 0.001)
                let pts = values.enumerated().map { i, v in
                    CGPoint(
                        x: geo.size.width * CGFloat(i) / CGFloat(values.count - 1),
                        y: geo.size.height - geo.size.height * CGFloat(v / peak)
                    )
                }
                Path { p in
                    p.move(to: CGPoint(x: pts[0].x, y: geo.size.height))
                    p.addLines(pts)
                    p.addLine(to: CGPoint(x: pts.last!.x, y: geo.size.height))
                    p.closeSubpath()
                }
                .fill(color.opacity(0.12))
                Path { p in
                    p.move(to: pts[0])
                    p.addLines(Array(pts.dropFirst()))
                }
                .stroke(color.opacity(0.85), lineWidth: 1.5)
            }
        }
        .frame(height: 22)
        .frame(maxWidth: 180)
        .clipped()
    }
}

/// Medidor centrado: anillo grueso con el valor dentro y brillo del
/// color de carga. Para los carriles de CPU y memoria.
struct LaneGauge: View {
    var value: String
    var fraction: Double
    var color: Color

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.white.opacity(0.1), lineWidth: 10)
                .frame(width: 92, height: 92)
            Circle()
                .trim(from: 0, to: max(fraction, 0.015))
                .stroke(color, style: StrokeStyle(lineWidth: 10, lineCap: .round))
                .frame(width: 92, height: 92)
                .rotationEffect(.degrees(-90))
                .shadow(color: color.opacity(0.45), radius: 8)
                .animation(.snappy(duration: 0.55), value: fraction)
            Text(value)
                .font(.notchMono(19))
                .monospacedDigit()
                .foregroundStyle(.white)
                .minimumScaleFactor(0.8)
        }
        .frame(width: 100, height: 100)
    }
}


// MARK: - Limpieza de datos temporales de agentes

/// Una papelera candidata: etiqueta, rutas y tamaño medido.
struct JunkRow: Identifiable {
    enum Kind {
        case trash       // papelera normal
        case vacuum      // compactar SQLite sin perder datos
        case worktree    // exige git status limpio
        case huge        // fichero enorme: papelera o borrado definitivo
    }
    let id: String
    var agent: String
    var label: String
    var paths: [String]
    var bytes: Int64 = 0
    var level: JunkLevel = .safe
    /// true si `du` no pudo medir alguna ruta: el sistema la tiene
    /// protegida (Downloads, Papelera, Group Containers) y hay que
    /// darle **Acceso total a disco** para que aparezca su tamaño.
    var needsFDA: Bool = false
    var kind: Kind = .trash
}

/// Nivel de seguridad: decide si entra en "Limpiar todo" y qué
/// confirmación pide al usuario.
enum JunkLevel: Int {
    case safe = 0        // temporales y logs: papelera directa
    case redownload = 1  // cachés: se vuelven a descargar
    case destructive = 2 // datos reales: jamás en "Limpiar todo"
}

/// Basura de agentes y herramientas de desarrollo. Ampliación con los
/// sitios reales encontrados en este Mac (temporales de OpenCode y
/// Playwright, cachés de Puppeteer/Serena/Codegraph, worktrees…).
/// Reglas: solo rutas dentro de $HOME, $TMPDIR o /tmp (canonizadas,
/// sin ".."), y solo se activa con todos los agentes parados.
final class JunkStore: ObservableObject {
    @Published var rows: [JunkRow] = []
    @Published var scanning = false
    @Published var lastCleaned = ""

    typealias TargetRow = (label: String, paths: [String], level: JunkLevel, kind: JunkRow.Kind)

    /// Destinos conocidos por familia (se filtran los inexistentes).
    static func targets() -> [(agent: String, rows: [TargetRow])] {
        let h = FileManager.default.homeDirectoryForCurrentUser.path
        let tmp = NSTemporaryDirectory() // /private/var/folders/…/T/
        return [
            (agent: "OpenCode", rows: [
                (tr("mac.dbLabel"),
                 ["\(h)/.local/share/opencode/opencode.db",
                  "\(h)/.local/share/opencode/opencode.db-wal",
                  "\(h)/.local/share/opencode/opencode.db-shm"],
                 .destructive, .vacuum),
                ("snapshots", ["\(h)/.local/share/opencode/snapshot"], .safe, .trash),
                ("logs", ["\(h)/.local/share/opencode/log"], .safe, .trash),
                ("shell", ["\(h)/.local/share/opencode/shell",
                           "\(h)/.local/share/opencode/tool-output"], .safe, .trash),
                ("cachés", ["\(h)/.cache/opencode"], .safe, .trash),
                ("temporales", ["\(tmp)/opencode-pty-501",
                                "\(tmp)/opencode/backend-dev.log",
                                "\(tmp)/opencode/bigint",
                                "\(tmp)/opencode/dzprobe",
                                "\(tmp)/opencode/norm2",
                                "\(tmp)/opencode/tutorials-backup",
                                "\(tmp)/opencode/partimos-pw-venv"], .safe, .trash),
            ]),
            (agent: "Opencode Desktop", rows: [
                ("cli", ["\(h)/Library/Application Support/ai.opencode.desktop/cli"], .redownload, .trash),
                ("caché", ["\(h)/Library/Application Support/ai.opencode.desktop/Cache"], .safe, .trash),
            ]),
            (agent: "Codex", rows: [
                ("logs", ["\(h)/.codex/logs_2.sqlite", "\(h)/.codex/logs_2.sqlite-shm", "\(h)/.codex/logs_2.sqlite-wal"], .safe, .trash),
                ("cola", ["\(h)/.codex/queue_1.sqlite", "\(h)/.codex/queue_1.sqlite-shm", "\(h)/.codex/queue_1.sqlite-wal"], .safe, .trash),
                ("historial", ["\(h)/.codex/sessions", "\(h)/.codex/history.jsonl"], .safe, .trash),
                ("runtimes", ["\(h)/.cache/codex-runtimes"], .redownload, .trash),
            ]),
            (agent: "Claude", rows: [
                ("sesiones", ["\(h)/.claude/sessions", "\(h)/.claude/session-env"], .safe, .trash),
                ("backups", ["\(h)/.claude/backups", "\(h)/.claude/ide"], .safe, .trash),
                ("historial", ["\(h)/.claude/projects", "\(h)/.claude/shell-snapshots", "\(h)/.claude/todos"], .safe, .trash),
                ("cachés", ["\(h)/Library/Application Support/Claude/Cache",
                            "\(h)/Library/Application Support/Claude/Code Cache",
                            "\(h)/Library/Application Support/Claude/GPUCache",
                            "\(h)/Library/Application Support/Claude/DawnWebGPUCache",
                            "\(h)/Library/Application Support/Claude/DawnGraphiteCache"], .safe, .trash),
                // Disco raíz de la VM (5,5 G): se vuelve a aprovisionar.
                ("vm rootfs", ["\(h)/Library/Application Support/Claude/vm_bundles/claudevm.bundle/rootfs.img"], .redownload, .huge),
            ]),
            (agent: "Android", rows: [
                // Datos del emulador (apps, cuentas): se pierden → destructivo.
                ("userdata", ["\(h)/.android/avd/Pixel_9_API36.avd/userdata-qemu.img.qcow2"], .destructive, .huge),
                // Snapshot de arranque en RAM: el emulador lo regenera.
                ("snapshot", ["\(h)/.android/avd/Pixel_9_API36.avd/snapshots/default_boot/ram.bin"], .redownload, .huge),
            ]),
            (agent: "Docker", rows: [
                // Disco de la VM: imágenes, contenedores y volúmenes.
                ("disco", ["\(h)/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"], .destructive, .huge),
            ]),
            (agent: "Cursor", rows: [
                ("cachés", ["\(h)/Library/Application Support/Cursor/Cache",
                            "\(h)/Library/Application Support/Cursor/logs",
                            "\(h)/Library/Application Support/Cursor/Crashpad"], .safe, .trash),
                ("workspaces", ["\(h)/Library/Application Support/Cursor/User/workspaceStorage"], .safe, .trash),
            ]),
            (agent: "VS Code", rows: [
                ("cachés", ["\(h)/Library/Application Support/Code/Cache",
                            "\(h)/Library/Application Support/Code/CachedData",
                            "\(h)/Library/Application Support/Code/GPUCache",
                            "\(h)/Library/Application Support/Code/logs",
                            "\(h)/Library/Application Support/Code/Crashpad"], .safe, .trash),
                ("workspaces", ["\(h)/Library/Application Support/Code/User/workspaceStorage"], .safe, .trash),
                ("cpptools", ["\(h)/Library/Caches/vscode-cpptools"], .redownload, .trash),
            ]),
            (agent: "Copilot", rows: [
                ("chats", ["\(h)/Library/Application Support/Copilot",
                           "\(h)/Library/Application Support/Code/User/globalStorage/github.copilot-chat"], .safe, .trash),
            ]),
            (agent: "Antigravity", rows: [
                ("cachés", ["\(h)/.antigravity/cache", "\(h)/.antigravity/logs", "\(h)/.antigravity/tmp"], .safe, .trash),
            ]),
            (agent: "Gemini", rows: [
                ("temporales", ["\(h)/.gemini/tmp", "\(h)/.gemini/cache"], .safe, .trash),
                ("logs", ["\(h)/.gemini/logs", "\(h)/.gemini/history"], .safe, .trash),
            ]),
            (agent: "Cline", rows: [
                ("chats", ["\(h)/Library/Application Support/Code/User/globalStorage/saoudrizwan.claude-dev"], .safe, .trash),
            ]),
            (agent: "Kilo", rows: [("cachés", ["\(h)/.kilo/cache", "\(h)/.kilo/logs"], .safe, .trash)]),
            (agent: "Crush", rows: [("logs", ["\(h)/.crush/logs", "\(h)/.crush/cache"], .safe, .trash)]),
            (agent: "Qwen", rows: [("cachés", ["\(h)/.qwen/cache", "\(h)/.qwen/logs"], .safe, .trash)]),
            (agent: "Pi", rows: [("cachés", ["\(h)/.pi/cache", "\(h)/.pi/logs"], .safe, .trash)]),
            (agent: "Hermes", rows: [("cachés", ["\(h)/.hermes/cache", "\(h)/.hermes/logs"], .safe, .trash)]),
            (agent: "Kimi", rows: [("cachés", ["\(h)/.kimi/cache", "\(h)/.kimi/logs"], .safe, .trash)]),
            (agent: "Grok", rows: [("cachés", ["\(h)/.grok/cache", "\(h)/.grok/logs"], .safe, .trash)]),
            (agent: "Droid", rows: [("cachés", ["\(h)/.droid/cache", "\(h)/.droid/logs", "\(h)/.factory/tool-logs"], .safe, .trash)]),
            (agent: "Serena", rows: [
                ("logs", ["\(h)/.serena/logs"], .safe, .trash),
                ("language servers", ["\(h)/.serena/language_servers/static"], .redownload, .trash),
            ]),
            (agent: "Codegraph", rows: [
                ("binario", ["\(h)/.codegraph/versions"], .redownload, .trash),
            ]),
            (agent: "Playwright", rows: [
                ("artifacts", ["\(tmp)/playwright-artifacts-*"], .safe, .trash),
                ("navegadores", ["\(h)/Library/Caches/ms-playwright"], .redownload, .trash),
                ("mcp", ["\(h)/Library/Caches/ms-playwright-mcp"], .redownload, .trash),
            ]),
            (agent: "Puppeteer", rows: [
                ("chrome", ["\(h)/.cache/puppeteer/chrome",
                            "\(h)/.cache/puppeteer/chrome-headless-shell"], .redownload, .trash),
            ]),
            (agent: "Metro", rows: [
                ("caché", ["\(tmp)/metro-cache"], .safe, .trash),
                ("logs", ["/tmp/metro-*.log"], .safe, .trash),
            ]),
            (agent: "Node", rows: [
                ("temporales", ["\(tmp)/node-compile-cache", "\(tmp)/jest_dx",
                                "\(tmp)/tsx-501", "\(tmp)/scoped_dir*"], .safe, .trash),
                ("gyp", ["\(h)/Library/Caches/node-gyp", "\(h)/Library/Caches/typescript",
                         "\(h)/Library/Caches/next-swc", "\(h)/Library/Caches/bun"], .redownload, .trash),
                ("uv", ["\(h)/.cache/uv"], .redownload, .trash),
            ]),
            (agent: "Cachés", rows: [
                ("paquetes", ["\(h)/Library/Caches/pnpm", "\(h)/Library/Caches/CocoaPods",
                              "\(h)/Library/Caches/electron"], .redownload, .trash),
                ("ollama", ["\(h)/Library/Caches/ollama"], .redownload, .trash),
                ("homebrew", ["\(h)/Library/Caches/Homebrew"], .redownload, .trash),
                ("actualizadores", ["\(h)/Library/Caches/com.microsoft.VSCode.ShipIt",
                                    "\(h)/Library/Caches/@opencode-aidesktop-updater"], .redownload, .trash),
            ]),
            (agent: "Tmp", rows: [
                ("logs", ["/tmp/porfolio-backend.log", "/tmp/spa.log", "/tmp/serve.log"], .safe, .trash),
                ("datos", ["/tmp/pre_*.sql", "/tmp/b.js", "/tmp/bundle.js", "/tmp/*.yaml"], .safe, .trash),
                ("vídeo", ["/tmp/bubble.mp4", "/tmp/bubble.mp4.sb-*"], .destructive, .huge),
            ]),
        ]
    }

    /// Expande globs y filtra rutas seguras (ver `JunkPaths` en
    /// NotchCore: zonas permitidas = $HOME, $TMPDIR y /tmp).
    static func safeExpand(_ raw: String) -> [String] {
        JunkPaths.expand(raw)
    }

    /// Worktrees de OpenCode (contienen `.git`): dos filas por cada uno —
    /// regenerables (node_modules/dist/build/png sueltos) y el completo.
    static func worktreeRows() -> [JunkRow] {
        let fm = FileManager.default
        let h = fm.homeDirectoryForCurrentUser.path
        let root = "\(h)/.local/share/opencode/worktree"
        guard let en = fm.enumerator(atPath: root) else { return [] }
        var roots: [String] = []
        for case let rel as String in en {
            let parts = rel.split(separator: "/")
            guard parts.count <= 5, parts.last == ".git" else { continue }
            var dir = String(rel)
            dir.removeLast(4) // quita ".git" (fichero en worktrees)
            let full = (root as NSString).appendingPathComponent(dir)
            if !roots.contains(full) { roots.append(full) }
        }
        var out: [JunkRow] = []
        for w in roots {
            let name = (w as NSString).lastPathComponent
            var regen = ["node_modules", "dist", "build"]
                .map { (w as NSString).appendingPathComponent($0) }
                .filter { fm.fileExists(atPath: $0) }
            if let kids = try? fm.contentsOfDirectory(atPath: w) {
                regen += kids.filter { $0.lowercased().hasSuffix(".png") }
                    .map { (w as NSString).appendingPathComponent($0) }
            }
            if !regen.isEmpty {
                let kb = duKB(regen)
                if kb > 0 {
                    out.append(JunkRow(id: w + "#regen", agent: "OpenCode",
                                       label: "\(tr("mac.wtRegen")) · \(name)",
                                       paths: regen, bytes: kb * 1024,
                                       level: .redownload, kind: .trash))
                }
            }
            let kbAll = duKB([w])
            if kbAll > 0 {
                out.append(JunkRow(id: w, agent: "OpenCode",
                                   label: "\(tr("mac.wtCode")) · \(name)",
                                   paths: [w], bytes: kbAll * 1024,
                                   level: .destructive, kind: .worktree))
            }
        }
        return out
    }

    /// Mide con `du` en background (rápido, sin permisos). Con TTL:
    /// entrar en la pestaña Mac no relanza `du` cada vez.
    func scan(force: Bool = false) {
        guard !scanning else {
            // Medición en vuelo: la petición de refresco NO se tira a
            // la basura, se hace al terminar. Antes un borrado con el
            // escaneo corriendo se quedaba sin refrescar («no veo
            // ningún cambio»).
            if force { pendingRescan = true }
            return
        }
        guard force || Date().timeIntervalSince(lastScan) > 60 else { return }
        scanning = true
        lastScan = Date()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            var out: [JunkRow] = []
            let fm = FileManager.default
            for fam in Self.targets() {
                for r in fam.rows {
                    let live = r.paths.flatMap { Self.safeExpand($0) }
                        .filter { fm.fileExists(atPath: $0) }
                    guard !live.isEmpty else { continue }
                    let kb = Self.duKB(live)
                    guard kb > 0 else { continue }
                    out.append(JunkRow(id: "\(fam.agent)/\(r.label)",
                                       agent: fam.agent, label: r.label,
                                       paths: live, bytes: kb * 1024,
                                       level: r.level, kind: r.kind))
                }
            }
            out += Self.worktreeRows()
            // Reglas del plan «NOTCH Cleaner» (JSON empaquetado en
            // NotchCore): lo que los destinos de arriba no cubran,
            // sin duplicar rutas ya medidas.
            out += Self.cleanerRows(covered: Set(out.flatMap(\.paths)), fm: fm)
            out.sort { $0.bytes > $1.bytes }
            DispatchQueue.main.async {
                self.rows = out
                self.scanning = false
                // Log de lo NO seguro (re-descarga/destructivo): es lo
                // que puede costar caro si se pulsa sin mirar.
                let risky = out.filter { $0.level != .safe }
                    .map { "\($0.agent)/\($0.label)=\(Self.formatBytes($0.bytes))" }
                fputs("NOTCH-LIMPIEZA filas=\(out.count) riesgo[\(risky.joined(separator: ", "))]\n", stderr)
                // Refresco que quedó pedido mientras medíamos.
                if self.pendingRescan {
                    self.pendingRescan = false
                    self.scan(force: true)
                }
            }
        }
    }

    private var lastScan = Date.distantPast
    /// Refresco pedido mientras otra medición corría (ver `scan`).
    private var pendingRescan = false

    static func duKB(_ paths: [String]) -> Int64 {
        let out = runCaptureAny("/usr/bin/du", ["-sk"] + paths) ?? ""
        return out.split(separator: "\n").compactMap { Int($0.split(separator: "\t").first ?? "") }.reduce(Int64(0)) { $0 + Int64($1) }
    }

    /// Igual que `duKB`, pero contando las líneas de salida: si sale
    /// menos que rutas, el sistema no nos deja leer alguna (Downloads,
    /// Papelera, Group Containers) → **Full Disk Access**, no error
    /// del limpiador. Es lo que marca la fila con el distintivo FDA.
    static func duKBChecked(_ paths: [String]) -> (kb: Int64, complete: Bool) {
        guard !paths.isEmpty else { return (0, true) }
        let out = runCaptureAny("/usr/bin/du", ["-sk"] + paths) ?? ""
        let lines = out.split(separator: "\n")
        let kb = lines.compactMap { Int64($0.split(separator: "\t").first ?? "") }
            .reduce(Int64(0)) { $0 + $1 }
        return (kb, lines.count >= paths.count)
    }

    /// Filas que salen de `CleanerRules` (el JSON empaquetado). El
    /// motor decide las rutas: aquí solo se mide y se pinta.
    private static func cleanerRows(covered: Set<String>, fm: FileManager) -> [JunkRow] {
        let home = fm.homeDirectoryForCurrentUser.path
        var out: [JunkRow] = []
        for rule in CleanerRules.actionable(CleanerRules.load()) {
            let live = CleanerRules.paths(of: rule, home: home)
                .filter { fm.fileExists(atPath: $0) && !covered.contains($0) }
            guard !live.isEmpty else { continue }
            let (kb, complete) = duKBChecked(live)
            guard kb > 0 else { continue }
            out.append(JunkRow(
                id: "cleaner/\(rule.id)",
                agent: focusName(rule.focus),
                label: rule.title ?? rule.id,
                paths: live,
                bytes: kb * 1024,
                level: rule.level == .safe ? .safe : .destructive,
                needsFDA: !complete,
                kind: rule.level == .safe ? .trash : .huge))
        }
        return out
    }

    /// Nombre de familia para la UI (los nombres propios no se
    /// traducen; el resto sigue el criterio de `targets()`).
    private static func focusName(_ focus: String) -> String {
        switch focus {
        case "caches": return "Cachés"
        case "xcode": return "Xcode"
        case "toolchains": return "Toolchains"
        case "opencode": return "OpenCode"
        case "android": return "Android"
        case "docker": return "Docker"
        case "claude": return "Claude"
        case "node": return "Node"
        default: return focus.capitalized
        }
    }

    /// A la papelera del Finder (recuperable). Devuelve movidos y fallos.
    @discardableResult
    static func trash(paths: [String]) -> (moved: Int, failed: Int) {
        var moved = 0, failed = 0
        for path in paths {
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
                moved += 1
            } catch {
                failed += 1
                // Sin esto el fallo era mudo: la fila no se movía y no
                // había ninguna pista de por qué.
                fputs("NOTCH-LIMPIEZA papelera-fallo \(path): \(error.localizedDescription)\n", stderr)
            }
        }
        return (moved, failed)
    }

    func trashRow(_ row: JunkRow) {
        // Dry-run: consta en el log QUÉ se mueve, antes de tocar nada.
        fputs("NOTCH-CLEAN dry-run papelera \(row.agent)/\(row.label): \(row.paths.joined(separator: " | "))\n", stderr)
        let r = Self.trash(paths: row.paths)
        lastCleaned = r.failed == 0
            ? "\(row.agent)/\(row.label) \(tr("mac.toTrash"))"
            : tr("mac.trashFails", r.failed)
        scan(force: true)
    }

    /// Compacta la base SQLite con VACUUM: reduce el tamaño SIN perder
    /// sesiones (el WAL se integra).
    func vacuum(_ row: JunkRow) {
        guard let db = row.paths.first else { return }
        let before = row.bytes
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
            p.arguments = [db, "VACUUM;"]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            var ran = false
            if (try? p.run()) != nil { ran = true; p.waitUntilExit() }
            let ok = ran && p.terminationStatus == 0
            let after = Self.duKB([db]) * 1024
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastCleaned = ok
                    ? "✓ \(row.agent)/\(row.label) \(Self.formatBytes(before)) → \(Self.formatBytes(after))"
                    : "✗ \(row.agent)/\(row.label)"
                self.scan(force: true)
            }
        }
    }

    /// Borra DEFINITIVAMENTE (sin papelera): para ficheros enormes.
    func deleteForever(_ row: JunkRow) {
        fputs("NOTCH-CLEAN dry-run definitivo \(row.agent)/\(row.label): \(row.paths.joined(separator: " | "))\n", stderr)
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var failed = 0
            for path in row.paths {
                do { try FileManager.default.removeItem(atPath: path) } catch {
                    failed += 1
                    fputs("NOTCH-LIMPIEZA borrado-fallo \(path): \(error.localizedDescription)\n", stderr)
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.lastCleaned = failed == 0
                    ? "✓ \(row.agent)/\(row.label)"
                    : tr("mac.trashFails", failed)
                self.scan(force: true)
            }
        }
    }

    /// ¿El worktree tiene cambios sin commitear? Si falla el comando
    /// (sin git…), se bloquea por seguridad.
    static func worktreeIsDirty(_ path: String) -> Bool {
        // `runCapture` ya devuelve nil si git falla: bloqueamos por
        // seguridad (mismo criterio que antes).
        guard let out = runCapture("/usr/bin/git", ["-C", path, "status", "--porcelain"]) else { return true }
        return !out.isEmpty
    }

    /// "Limpiar todo": solo papelera y no-destructivos (nunca la base
    /// de datos ni el código de un worktree).
    var cleanableRows: [JunkRow] {
        rows.filter { $0.kind == .trash && $0.level != .destructive }
    }

    var cleanableBytes: Int64 { cleanableRows.reduce(0) { $0 + $1.bytes } }

    var cleanableHasRedownload: Bool { cleanableRows.contains { $0.level == .redownload } }

    var allBytes: Int64 { rows.reduce(0) { $0 + $1.bytes } }

    func cleanAll() {
        let all = cleanableRows.flatMap(\.paths)
        guard !all.isEmpty else { return }
        // Dry-run agrupado del «Limpiar seguro».
        fputs("NOTCH-CLEAN dry-run seguro (\(cleanableRows.count) filas): \(all.joined(separator: " | "))\n", stderr)
        let r = Self.trash(paths: all)
        lastCleaned = r.failed == 0
            ? "\(Self.formatBytes(cleanableBytes)) \(tr("mac.toTrash"))"
            : tr("mac.trashFails", r.failed)
        scan(force: true)
    }

    static func formatBytes(_ b: Int64) -> String {
        if b >= 1_073_741_824 { return String(format: "%.1f GB", Double(b) / 1_073_741_824) }
        if b >= 1_048_576 { return String(format: "%.0f MB", Double(b) / 1_048_576) }
        return "\(max(1, Int(b / 1024))) MB"
    }
}

/// Sección LIMPIEZA: qué basura hay, por nivel de riesgo, con acciones
/// especiales (compactar, worktree con git, borrado definitivo).
/// Solo activo con todos los agentes parados. Plegable.
struct JunkSectionView: View {
    var store: SessionStore
    @ObservedObject var junk: JunkStore
    @ObservedObject private var settings = NotchSettings.shared
    var folded: Binding<Bool>
    /// Uso del disco (0..1): semáforo de la cabecera (>85 % rojo).
    var diskFrac: Double = 0

    private var allIdle: Bool { store.active.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                folded.wrappedValue.toggle()
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.7))
                        .frame(width: 18, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color.white.opacity(0.10))
                        )
                    Text(tr("mac.junk").uppercased())
                        .font(.notchMono(10))
                        .foregroundStyle(Color.white.opacity(0.6))
                        .kerning(1.2)
                    if junk.scanning {
                        Text(tr("mac.measuring")).font(.notchMono(10)).foregroundStyle(.secondary)
                    } else if !junk.rows.isEmpty {
                        Text(JunkStore.formatBytes(junk.allBytes)).font(.notchMono(10)).foregroundStyle(Color.white.opacity(0.38)).monospacedDigit()
                    }
                    // Semáforo de disco: verde <70 % · ámbar <80 % ·
                    // rojo por encima (el plan fija el aviso en85 %).
                    if diskFrac > 0 {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(severityColor(fraction: diskFrac))
                                .frame(width: 7, height: 7)
                                .shadow(color: severityColor(fraction: diskFrac).opacity(0.65), radius: 3)
                            Text("\(Int((diskFrac * 100).rounded()))%")
                                .font(.notchMono(10))
                                .foregroundStyle(severityColor(fraction: diskFrac))
                                .monospacedDigit()
                        }
                        .help(tr("mac.diskHelp"))
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.4))
                        .rotationEffect(.degrees(folded.wrappedValue ? 0 : 90))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if !folded.wrappedValue {
                junkBody.padding(.top, 6)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(LinearGradient(colors: [Color.white.opacity(0.058), Color.white.opacity(0.028)],
                                     startPoint: .top, endPoint: .bottom))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.13), Color.white.opacity(0.055)],
                                             startPoint: .top, endPoint: .bottom), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.20), radius: 10, y: 5)
    }

    /// Insignia de nivel: ✓ seguro · ↓ se re-descarga · ! destructivo.
    private func levelBadge(_ level: JunkLevel) -> some View {
        let icon: String
        let color: Color
        switch level {
        case .safe: icon = "checkmark"; color = Color(hex: "2F9E6E")
        case .redownload: icon = "arrow.down"; color = Color(hex: "4C8FD8")
        case .destructive: icon = "exclamationmark"; color = Color(hex: "F2B33D")
        }
        return Image(systemName: icon)
            .font(.system(size: 7, weight: .bold))
            .foregroundStyle(color)
            .frame(width: 16, height: 16)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(color.opacity(0.15))
            )
    }

    /// ¿La fila está bloqueada? Solo si el agente DUEÑO de esos
    /// archivos está trabajando. Antes se bloqueaba con CUALQUIER
    /// agente vivo — y OpenCode está casi siempre —, así que no se
    /// podía borrar nada («le doy a eliminar y no hace nada»).
    private func ownerBusy(_ row: JunkRow) -> Bool {
        let name = row.agent.lowercased()
        return store.active.contains { s in
            let d = s.agent.displayName.lowercased()
            return d == name || d.hasPrefix(name) || name.hasPrefix(d)
        }
    }

    @ViewBuilder
    private func rowButtons(_ row: JunkRow) -> some View {
        // Familias sin agente (Docker, Android, Node, Cachés…) nunca
        // se bloquean: no hay nada suyo corriendo que se pudiera romper.
        let busy = ownerBusy(row)
        switch row.kind {
        case .trash:
            Button {
                junk.trashRow(row)
            } label: {
                Image(systemName: "trash").font(.system(size: 10))
            }
            .buttonStyle(NotchGhostButton(size: .mini))
            .disabled(busy)
            .help(busy ? tr("mac.waitAgents") : tr("mac.toTrash"))
        case .vacuum:
            HStack(spacing: 4) {
                Button(tr("mac.vacuum")) { junk.vacuum(row) }
                    .buttonStyle(NotchGhostButton(size: .mini, tint: Color(hex: "4C8FD8")))
                    .disabled(busy)
                    .help(busy ? tr("mac.waitAgents") : tr("mac.vacuum"))
                Button { confirmRow(row, forever: false) } label: {
                    Image(systemName: "trash").font(.system(size: 10))
                }
                .buttonStyle(NotchGhostButton(size: .mini, tint: Color(hex: "F2B33D")))
                .disabled(busy)
                .help(busy ? tr("mac.waitAgents") : tr("mac.toTrash"))
            }
        case .worktree:
            Button { worktreeAction(row) } label: {
                Image(systemName: "trash").font(.system(size: 10))
            }
            .buttonStyle(NotchGhostButton(size: .mini, tint: Color(hex: "F2B33D")))
            .disabled(busy)
            .help(busy ? tr("mac.waitAgents") : tr("mac.toTrash"))
        case .huge:
            HStack(spacing: 4) {
                Button { confirmRow(row, forever: false) } label: {
                    Image(systemName: "trash").font(.system(size: 10))
                }
                .buttonStyle(NotchGhostButton(size: .mini, tint: Color(hex: "F2B33D")))
                .disabled(busy)
                .help(busy ? tr("mac.waitAgents") : tr("mac.toTrash"))
                Button { confirmRow(row, forever: true) } label: {
                    Image(systemName: "xmark.bin.fill").font(.system(size: 10))
                }
                .buttonStyle(NotchGhostButton(size: .mini, tint: Color(hex: "E0574B")))
                .disabled(busy)
                .help(busy ? tr("mac.waitAgents") : tr("mac.deleteForever"))
            }
        }
    }

    @ViewBuilder
    private var junkBody: some View {
        if junk.rows.isEmpty, !junk.scanning {
            Text(tr("mac.noJunk")).font(.caption).foregroundStyle(.secondary)
        } else {
            // Detalle por foco: familias con cabecera y subtotal
            // (con la lista corta no hace falta y solo añade ruido).
            ForEach(junkGroups, id: \.name) { g in
                if junk.rows.count > 6 {
                    HStack(spacing: 6) {
                        Text(g.name.uppercased())
                            .font(.notchMono(9))
                            .foregroundStyle(settings.accent.opacity(0.85))
                            .kerning(1)
                        Spacer()
                        Text(JunkStore.formatBytes(g.bytes))
                            .font(.notchMono(9))
                            .foregroundStyle(Color.white.opacity(0.35))
                            .monospacedDigit()
                    }
                    .padding(.top, 4)
                }
                ForEach(g.rows) { row in junkRow(row) }
            }
            // Limpiar seguro: solo papelera + re-descargables (jamás
            // datos destructivos: base de datos ni código).
            Button(allIdle ? tr("mac.cleanAll") : tr("mac.waitAgents")) {
                confirmClean()
            }
            .buttonStyle(NotchPrimaryButton(size: .small, color: Color(hex: "E0574B")))
            .disabled(!allIdle || junk.cleanableRows.isEmpty)
        }
        if !junk.lastCleaned.isEmpty {
            Text(junk.lastCleaned).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    /// Familias (agente) en orden de mayor a menor ocupación, con su
    /// subtotal: es el «detalle por foco» del plan.
    private var junkGroups: [(name: String, bytes: Int64, rows: [JunkRow])] {
        var order: [String] = []
        var map: [String: [JunkRow]] = [:]
        for r in junk.rows where map[r.agent] == nil {
            order.append(r.agent)
            map[r.agent] = []
        }
        for r in junk.rows { map[r.agent]?.append(r) }
        return order.compactMap { name in
            guard let rows = map[name] else { return nil }
            return (name, rows.map(\.bytes).reduce(0, +), rows)
        }
    }

    private func junkRow(_ row: JunkRow) -> some View {
        HStack(spacing: 6) {
            levelBadge(row.level)
            Circle()
                .fill(agentColor(for: row.agent, default: Color.gray))
                .frame(width: 7, height: 7)
            Text("\(row.agent) · \(row.label)")
                .font(.notchMono(11)).foregroundStyle(.white.opacity(0.9)).lineLimit(1)
            // El sistema nos ha bloqueado alguna ruta: hace falta
            // Acceso total a disco para ver su tamaño real.
            if row.needsFDA {
                Text("FDA")
                    .font(.notchMono(8))
                    .foregroundStyle(Color(hex: "F2B33D"))
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Capsule().fill(Color(hex: "F2B33D").opacity(0.15)))
                    .help(tr("mac.needsFDA"))
            }
            Spacer()
            Text(JunkStore.formatBytes(row.bytes))
                .font(.notchMono(10)).foregroundStyle(.secondary).monospacedDigit()
            rowButtons(row)
        }
    }

    /// Papelera con confirmación explícita (datos destructivos).
    private func confirmRow(_ row: JunkRow, forever: Bool) {
        // Diagnóstico: si «no hace nada», al menos se ve si el botón
        // llegó a dispararse (y con qué fila).
        fputs("NOTCH-LIMPIEZA confirm \(row.agent)/\(row.label) forever=\(forever)\n", stderr)
        notchHidePanelForDialog()
        let a = NSAlert()
        a.messageText = tr("mac.dangerTitle")
        a.informativeText = tr(forever ? "mac.deleteBody" : "mac.dangerBody",
                               row.label, JunkStore.formatBytes(row.bytes))
        a.addButton(withTitle: tr(forever ? "mac.deleteForever" : "mac.toTrash"))
        a.addButton(withTitle: tr("mac.cancel"))
        if a.runModal() == .alertFirstButtonReturn {
            if forever {
                // Doble confirmación para el borrado definitivo.
                let b = NSAlert()
                b.messageText = row.label
                b.informativeText = tr("mac.deleteBody", row.label, JunkStore.formatBytes(row.bytes))
                b.addButton(withTitle: tr("mac.deleteForever"))
                b.addButton(withTitle: tr("mac.cancel"))
                if b.runModal() == .alertFirstButtonReturn {
                    junk.deleteForever(row)
                }
            } else {
                junk.trashRow(row)
            }
        }
    }

    /// Worktree: bloqueado si hay cambios sin commitear.
    private func worktreeAction(_ row: JunkRow) {
        let path = row.paths.first ?? ""
        DispatchQueue.global(qos: .userInitiated).async {
            let dirty = JunkStore.worktreeIsDirty(path)
            DispatchQueue.main.async {
                if dirty {
                    notchHidePanelForDialog()
                    let a = NSAlert()
                    a.messageText = tr("mac.wtDirty")
                    a.informativeText = row.label
                    a.addButton(withTitle: tr("mac.cancel"))
                    a.runModal()
                } else {
                    self.confirmRow(row, forever: false)
                }
            }
        }
    }

    private func confirmClean() {
        let rows = junk.cleanableRows
        guard !rows.isEmpty else { return }
        notchHidePanelForDialog()
        let a = NSAlert()
        a.messageText = tr("mac.cleanTitle", JunkStore.formatBytes(junk.cleanableBytes))
        var body = tr("mac.cleanBody", Set(rows.map(\.agent)).sorted().joined(separator: ", "))
        if junk.cleanableHasRedownload {
            body += "\n\n" + tr("mac.cleanRedownload")
        }
        a.informativeText = body
        a.addButton(withTitle: tr("mac.cleanOk"))
        a.addButton(withTitle: tr("mac.cancel"))
        if a.runModal() == .alertFirstButtonReturn {
            junk.cleanAll()
        }
    }
}
#endif
