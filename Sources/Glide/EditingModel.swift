import Foundation
import GlideCore

/// Edits: trim, zoom segments, undo/redo. Every change goes through `edit` (one undo step) or
/// `beginInteractive`/`updateInteractive`/`endInteractive` (a drag = one undo step).
/// The pure logic lives in GlideCore's `EditOperations` / `EditHistory`.
extension AppModel {
    var duration: Double { project?.manifest.duration ?? 0 }

    /// Zooms as shown on the timeline: the user's list, or the automatic ones.
    var displayedZooms: [ZoomSegment] { edits.zooms ?? autoZooms }
    var zoomsAreEdited: Bool { edits.zooms != nil }

    var speed: Double { edits.playbackSpeed }

    var selectedZoom: ZoomSegment? {
        guard let id = selectedZoomID else { return nil }
        return displayedZooms.first { $0.id == id }
    }

    func resetEditingState(edits: ProjectEdits) {
        self.edits = edits
        history = EditHistory()
        selectedZoomID = nil
        clipSelected = false
        refreshAutoZooms()
        updateUndoFlags()
    }

    func refreshAutoZooms() {
        guard let project else { autoZooms = []; return }
        var p = project
        p.edits.zooms = nil
        autoZooms = p.effectiveZooms(settings: settings)
    }

    // MARK: Core mutation

    private func apply(_ e: ProjectEdits) {
        let replan = e.playbackSpeed != edits.playbackSpeed || e.crop != edits.crop
        edits = e
        project?.edits = e
        // Automatic zooms are planned on the sped-up timeline and inside the crop, so they change with both.
        if replan { refreshAutoZooms() }
        preview.update(edits: e)
        if let id = selectedZoomID, !displayedZooms.contains(where: { $0.id == id }) { selectedZoomID = nil }
    }

    private func save() {
        do { try project?.saveEdits() } catch { phase = .failed("Could not save edits: \(error)") }
    }

    private func updateUndoFlags() {
        canUndo = history.canUndo
        canRedo = history.canRedo
    }

    func edit(_ change: (inout ProjectEdits) -> Void) {
        var e = edits
        change(&e)
        guard e != edits else { return }
        history.record(edits)
        apply(e)
        save()
        updateUndoFlags()
    }

    func beginInteractive() {
        history.begin(edits)
        updateUndoFlags()
    }

    func updateInteractive(_ change: (inout ProjectEdits) -> Void) {
        var e = edits
        change(&e)
        if e != edits { apply(e) }
    }

    func endInteractive() {
        if history.end(edits) { save() }
        updateUndoFlags()
    }

    func undo() {
        guard let prev = history.undo(edits) else { return }
        apply(prev)
        save()
        updateUndoFlags()
    }

    func redo() {
        guard let next = history.redo(edits) else { return }
        apply(next)
        save()
        updateUndoFlags()
    }

    // MARK: Zooms

    /// The editable list for `e` (materializes the automatic zooms on first edit), sorted by start.
    private func zooms(of e: ProjectEdits) -> [ZoomSegment] {
        (e.zooms ?? autoZooms).sorted { $0.start < $1.start }
    }

    func dragZoom(id: String, origin: ZoomSegment, dStart: Double, dEnd: Double) {
        updateInteractive { e in
            e.zooms = EditOperations.dragZoom(zooms(of: e), id: id, origin: origin, dStart: dStart, dEnd: dEnd,
                                              duration: duration, settings: settings)
        }
    }

    func updateZoom(id: String, interactive: Bool, _ change: @escaping (inout ZoomSegment) -> Void) {
        let body: (inout ProjectEdits) -> Void = { e in
            var zs = self.zooms(of: e)
            guard let i = zs.firstIndex(where: { $0.id == id }) else { return }
            change(&zs[i])
            e.zooms = zs
        }
        if interactive { updateInteractive(body) } else { edit(body) }
    }

    /// Copies the zoom level, follow and canvas settings of zoom `id` to every zoom (one undo step).
    /// Each zoom keeps its own position, re-clamped for the new level.
    func applyZoomSettingsToAll(from id: String) {
        guard let src = displayedZooms.first(where: { $0.id == id }), let project else { return }
        let settings = settings
        edit { e in
            e.zooms = self.zooms(of: e).map { z in
                var z = z
                z.scale = src.scale
                z.follow = src.follow
                z.zoomCanvas = src.zoomsCanvas(settings)
                let area = project.cameraRect(settings: settings, canvas: src.zoomsCanvas(settings))
                let c = CameraPlanner.clampCenter(x: z.centerX - area.minX, y: z.centerY - area.minY, scale: z.scale,
                                                  W: area.width, H: area.height)
                z.centerX = c.x + area.minX; z.centerY = c.y + area.minY
                return z
            }
        }
    }

    /// Whether every zoom already has the level, follow and canvas settings of zoom `id`.
    func allZoomsMatch(_ id: String) -> Bool {
        guard let src = displayedZooms.first(where: { $0.id == id }) else { return true }
        return displayedZooms.allSatisfy { abs($0.scale - src.scale) < 1e-6 && $0.follow == src.follow
            && $0.zoomsCanvas(settings) == src.zoomsCanvas(settings) }
    }

    /// Sets whether zoom `id` magnifies the whole canvas, keeping its centre inside the new area.
    func setZoomCanvas(id: String, _ on: Bool) {
        guard let project else { return }
        let area = project.cameraRect(settings: settings, canvas: on)
        updateZoom(id: id, interactive: false) { z in
            z.zoomCanvas = on
            let c = CameraPlanner.clampCenter(x: z.centerX, y: z.centerY, scale: z.scale, in: area)
            z.centerX = c.x; z.centerY = c.y
        }
    }

    func addZoom(at t: Double) {
        let zs = zooms(of: edits)
        if let hit = zs.first(where: { t >= $0.start && t <= $0.end }) { selectedZoomID = hit.id; return }
        guard let project else { return }
        let crop = project.cropRect
        var center = (x: crop.midX, y: crop.midY)
        if let plan = preview.renderer?.plan, !plan.cursor.isEmpty { center = plan.cursor(at: t) }
        // 2 s of output time.
        guard let seg = EditOperations.newZoom(in: zs, at: t, duration: duration, scale: min(max(settings.maxZoom, 1.25), 4),
                                               center: center, length: 2 * speed, settings: settings) else { return }
        edit { e in e.zooms = (self.zooms(of: e) + [seg]).sorted { $0.start < $1.start } }
        selectedZoomID = seg.id
    }

    func deleteZoom(id: String) {
        edit { e in e.zooms = self.zooms(of: e).filter { $0.id != id } }
        if selectedZoomID == id { selectedZoomID = nil }
    }

    func resetZoomsToAutomatic() {
        edit { $0.zooms = nil }
        selectedZoomID = nil
    }

    // MARK: Crop

    var isCropped: Bool { edits.crop != nil }

    /// Sets the crop in video pixels (nil = the whole recording). One undo step.
    func setCrop(_ crop: PixelRect?) {
        guard let project else { return }
        let c = GlideProject.validCrop(crop, videoWidth: Double(project.manifest.videoWidth),
                                       videoHeight: Double(project.manifest.videoHeight))
        edit { $0.crop = c }
    }

    func resetCrop() { setCrop(nil) }

    // MARK: Trim

    func dragTrim(start: Double? = nil, end: Double? = nil) {
        updateInteractive { e in e = EditOperations.trimmed(e, start: start, end: end, duration: duration) }
    }

    func resetTrim() {
        edit { $0.trimStart = 0; $0.trimEnd = nil }
    }

    // MARK: Clip

    func selectClip() {
        clipSelected = true
        selectedZoomID = nil
    }

    // MARK: Audio

    var audioTracks: [MediaTrack] { project?.manifest.audioTracks ?? [] }

    func setVolume(_ v: Double, for kind: String, interactive: Bool) {
        if interactive { updateInteractive { $0.setVolume(v, for: kind) } } else { edit { $0.setVolume(v, for: kind) } }
    }

    func setSpeed(_ v: Double) {
        edit { $0.speed = abs(v - 1) < 1e-9 ? nil : v }
    }
}
