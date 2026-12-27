#if os(iOS)
#if DEBUG
import KinofinModels
import SwiftUI

struct ApproveGalleryView: View {
    let name: String
    @State private var open = true
    @State private var phase: ApprovePresentation.Phase

    init(name: String) {
        self.name = name
        _phase = State(initialValue: name == "approve-working" ? .working : name == "approve-done" ? .done
            : ["approve-failed", "approve-partial"].contains(name) ? .failed : .ready)
    }

    var body: some View {
        // Over whatever is on screen: a title page here.
        TitlePageGallery(name: "movie")
            .sheet(isPresented: $open) {
                ApproveSheetView(values: values, approve: { phase = .done }, close: { open = false })
            }
    }

    private var values: ApprovePresentation {
        var rows = [ApprovePresentation.Row(id: "bristol", name: "Bristol", code: "123456"),
            ApprovePresentation.Row(id: "edinburgh", name: "Edinburgh", code: "654321")]
        if name == "approve-one" { rows.removeLast() }
        if name == "approve-unknown-server" { rows = [] }
        if phase == .done { for index in rows.indices { rows[index].outcome = .accepted } }
        if phase == .failed {
            rows[0].outcome = name == "approve-partial" ? .accepted : .rejected
            rows[1].outcome = .unreachable
        }
        return ApprovePresentation(name: "Living Room", kind: .tv,
            person: FirstRunPerson(id: "owner", name: "Alex"), rows: rows, phase: phase)
    }
}
#endif
#endif
