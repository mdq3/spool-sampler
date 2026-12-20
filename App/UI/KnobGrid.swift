import SamplerCore
import SwiftUI

/// The controls of the current page: the FX chain, the MIX page, or a plain knob grid.
struct PageControls: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.nav.page {
        case .fx: EmptyView() // shown by the tray itself, outside this page's scroll view
        case .master: MixPage().padding(.top, 4)
        default: knobs
        }
    }

    @ViewBuilder private var knobs: some View {
        let sections = model.nav.page == .mod ? model.modSections : model.nav.page.sections(mode: model.mode, modSlot: model.nav.modSlot)
        if sections.isEmpty && model.nav.page == .source {
            Text("Plays straight from the tape head.\nShape it on the TAPE page, or switch to CHOP or GRAIN above.")
                .font(Theme.Fonts.value)
                .foregroundStyle(Theme.dim)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.top, 18)
        }
        VStack(alignment: .leading, spacing: 20) {
            ForEach(sections) { section in
                VStack(alignment: .leading, spacing: 10) {
                    if let title = section.title {
                        Text(title)
                            .font(Theme.mono(10, weight: .bold))
                            .tracking(2)
                            .foregroundStyle(Theme.dim)
                    }
                    KnobGrid(params: section.params)
                }
            }
            // A sequence slot's steps, below its controls: taller than the half tray has left, so the tray scrolls.
            if model.nav.page == .mod, model.seqTrigger(slot: model.nav.modSlot) != nil {
                StepEditor(slot: model.nav.modSlot).frame(height: StepEditor.height)
            }
        }
        .padding(.top, 4)
    }
}

/// Four columns of knobs; a few controls (`Page.columnSpan`) take two columns.
struct KnobGrid: View {
    let params: [SCParamID]

    var body: some View {
        ColumnsLayout(columns: 4, horizontalSpacing: 8, verticalSpacing: 14) {
            ForEach(params, id: \.rawValue) { p in
                ParamControl(param: p)
                    .layoutValue(key: ColumnSpan.self, value: Page.columnSpan(p))
            }
        }
    }
}

/// How many columns a view takes in a `ColumnsLayout`.
struct ColumnSpan: LayoutValueKey {
    static let defaultValue = 1
}

/// Equal-width columns filling the offered width, packed row by row; a view that doesn't fit in what's left of a
/// row starts the next. Column widths come from the width alone (unlike `Grid`, whose columns can grow past the
/// screen when a spanning cell sits above a part-filled row), so the layout never gets wider than offered.
struct ColumnsLayout: Layout {
    var columns: Int
    var horizontalSpacing: CGFloat
    var verticalSpacing: CGFloat

    private struct Cell {
        let index: Int
        let column: Int
        let span: Int
    }

    private func rows(_ subviews: Subviews) -> [[Cell]] {
        var rows: [[Cell]] = [[]]
        var used = 0
        for (i, view) in subviews.enumerated() {
            let span = min(columns, max(1, view[ColumnSpan.self]))
            if used + span > columns { rows.append([]); used = 0 }
            rows[rows.count - 1].append(Cell(index: i, column: used, span: span))
            used += span
        }
        return rows.filter { !$0.isEmpty }
    }

    private func unit(_ width: CGFloat) -> CGFloat {
        max(0, (width - horizontalSpacing * CGFloat(columns - 1)) / CGFloat(columns))
    }

    private func cellWidth(_ span: Int, unit: CGFloat) -> CGFloat {
        unit * CGFloat(span) + horizontalSpacing * CGFloat(span - 1)
    }

    private func rowHeight(_ row: [Cell], _ subviews: Subviews, unit: CGFloat) -> CGFloat {
        row.map { subviews[$0.index].sizeThatFits(ProposedViewSize(width: cellWidth($0.span, unit: unit), height: nil)).height }
            .max() ?? 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        let u = unit(width)
        let rows = rows(subviews)
        let heights = rows.map { rowHeight($0, subviews, unit: u) }
        return CGSize(width: width, height: heights.reduce(0, +) + verticalSpacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let u = unit(bounds.width)
        var y = bounds.minY
        for row in rows(subviews) {
            let height = rowHeight(row, subviews, unit: u)
            for cell in row {
                let w = cellWidth(cell.span, unit: u)
                let x = bounds.minX + CGFloat(cell.column) * (u + horizontalSpacing)
                subviews[cell.index].place(at: CGPoint(x: x + w / 2, y: y),
                                           anchor: .top,
                                           proposal: ProposedViewSize(width: w, height: height))
            }
            y += height + verticalSpacing
        }
    }
}
