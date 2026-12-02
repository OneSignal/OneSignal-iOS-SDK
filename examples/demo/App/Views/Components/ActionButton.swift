/**
 * Modified MIT License
 *
 * Copyright 2024 OneSignal
 *
 * Permission is hereby granted, free of charge, to any person obtaining a copy
 * of this software and associated documentation files (the "Software"), to deal
 * in the Software without restriction, including without limitation the rights
 * to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 * copies of the Software, and to permit persons to whom the Software is
 * furnished to do so, subject to the following conditions:
 *
 * 1. The above copyright notice and this permission notice shall be included in
 * all copies or substantial portions of the Software.
 *
 * 2. All copies of substantial portions of the Software may only be used in connection
 * with services provided by OneSignal.
 *
 * THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
 * IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
 * FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
 * AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
 * LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
 * OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
 * THE SOFTWARE.
 */

import SwiftUI

enum ActionButtonStyle {
    case primary
    case secondary
}

/// Full-width section button: 40 tall, radius 10, 13 medium label.
struct ActionButton: View {
    let title: String
    let style: ActionButtonStyle
    let icon: Image?
    let isDisabled: Bool
    let accessibilityID: String
    let action: () -> Void

    init(
        _ title: String,
        style: ActionButtonStyle = .primary,
        icon: Image? = nil,
        isDisabled: Bool = false,
        accessibilityID: String,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.style = style
        self.icon = icon
        self.isDisabled = isDisabled
        self.accessibilityID = accessibilityID
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon = icon {
                    icon.font(.system(size: OS.Layout.infoIconSize, weight: .semibold))
                }
                Text(title)
                    .font(OS.Font.button)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: OS.Layout.buttonHeight)
            .foregroundColor(foregroundColor)
        }
        .buttonStyle(ActionButtonChrome(background: backgroundColor, border: borderColor))
        .disabled(isDisabled)
        .accessibilityIdentifier(accessibilityID)
    }

    private var backgroundColor: Color {
        switch style {
        case .primary:   return isDisabled ? OS.Color.neutralBackground : OS.Color.primary
        case .secondary: return .clear
        }
    }

    private var foregroundColor: Color {
        if isDisabled { return OS.Color.grey500 }
        switch style {
        case .primary:   return .white
        case .secondary: return OS.Color.ink
        }
    }

    private var borderColor: Color? {
        style == .secondary ? OS.Color.controlBorder : nil
    }
}

/// Pressed buttons darken under a 12% black overlay.
private struct ActionButtonChrome: ButtonStyle {
    let background: Color
    let border: Color?

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: OS.Radius.button)
        configuration.label
            .background(background)
            .overlay(Color.black.opacity(configuration.isPressed ? 0.12 : 0))
            .clipShape(shape)
            .overlay {
                if let border {
                    shape.strokeBorder(border, lineWidth: OS.Layout.buttonBorderWidth)
                }
            }
            .contentShape(shape)
    }
}

/// Lays out section buttons two per row. An odd last button spans both
/// columns. Conditionally hidden buttons drop out, so the grid reflows.
struct ButtonGrid: Layout {
    var spacing: CGFloat = OS.Spacing.gap

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let heights = rowHeights(width: width, subviews: subviews)
        let gaps = spacing * CGFloat(max(heights.count - 1, 0))
        return CGSize(width: width, height: heights.reduce(0, +) + gaps)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let heights = rowHeights(width: bounds.width, subviews: subviews)
        var rowTop = bounds.minY
        for (row, height) in heights.enumerated() {
            for (column, frame) in cellFrames(row: row, width: bounds.width, count: subviews.count).enumerated() {
                subviews[row * 2 + column].place(
                    at: CGPoint(x: bounds.minX + frame.minX, y: rowTop),
                    proposal: ProposedViewSize(width: frame.width, height: height)
                )
            }
            rowTop += height + spacing
        }
    }

    private func rowHeights(width: CGFloat, subviews: Subviews) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: 2).map { first in
            cellFrames(row: first / 2, width: width, count: subviews.count)
                .enumerated()
                .map { column, frame in
                    subviews[first + column].sizeThatFits(ProposedViewSize(width: frame.width, height: nil)).height
                }
                .max() ?? 0
        }
    }

    /// Horizontal extent of each cell in `row`; one full-width cell for an odd last button.
    private func cellFrames(row: Int, width: CGFloat, count: Int) -> [(minX: CGFloat, width: CGFloat)] {
        if row * 2 + 1 == count { return [(0, width)] }
        let half = (width - spacing) / 2
        return [(0, half), (half + spacing, half)]
    }
}
