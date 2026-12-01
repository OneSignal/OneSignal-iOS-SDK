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

// MARK: - Dialog container

/// Standard dialog body: a 20 semibold title, the supplied fields, and a Cancel / confirm action row.
struct OSDialog<Content: View>: View {
    let title: String
    let confirmLabel: String
    let isConfirmEnabled: Bool
    let confirmAccessibilityID: String
    let cancelAccessibilityID: String
    let onConfirm: () -> Void
    let onCancel: () -> Void
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        confirmLabel: String = "Save",
        isConfirmEnabled: Bool = true,
        confirmAccessibilityID: String = "dialog_confirm_button",
        cancelAccessibilityID: String = "dialog_cancel_button",
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.confirmLabel = confirmLabel
        self.isConfirmEnabled = isConfirmEnabled
        self.confirmAccessibilityID = confirmAccessibilityID
        self.cancelAccessibilityID = cancelAccessibilityID
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        self.content = content
    }

    var body: some View {
        OSDialogChrome(title: title) {
            content()
        } actions: {
            OSDialogActionButton(
                title: "Cancel",
                accessibilityID: cancelAccessibilityID,
                isCancel: true,
                action: onCancel
            )
            OSDialogActionButton(
                title: confirmLabel,
                accessibilityID: confirmAccessibilityID,
                isEnabled: isConfirmEnabled,
                action: onConfirm
            )
        }
    }
}

/// Dialog card layout shared by every dialog: 20 padding around the title and content,
/// 12 between them, and a trailing action row with 12 above and below.
struct OSDialogChrome<Content: View, Actions: View>: View {
    let title: String
    var titleAccessibilityID: String?
    @ViewBuilder let content: () -> Content
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(OS.Font.headline)
                .foregroundColor(OS.Color.ink)
                .accessibilityIdentifier(titleAccessibilityID ?? "")

            content()
                .padding(.top, 12)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                actions()
            }
            .padding(.top, 12)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(OS.Color.cardBackground)
    }
}

// MARK: - Dialog action button

/// Text action for dialog footers: 14 semibold, osPrimary to confirm, osGrey700 to cancel.
struct OSDialogActionButton: View {
    let title: String
    let accessibilityID: String
    var isEnabled: Bool = true
    var isCancel: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(OS.Font.sans(14, .semibold))
                .foregroundColor(color)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityIdentifier(accessibilityID)
    }

    private var color: Color {
        if !isEnabled { return OS.Color.grey500 }
        return isCancel ? OS.Color.grey700 : OS.Color.primary
    }
}

// MARK: - Dialog text inputs

/// Bordered dialog input: radius 10, 12 x 10 padding (about 44 tall for one line),
/// 1 osControlBorder border, 2 osPrimary when focused. Pass `lines` for a multi-line
/// field that starts at the lower bound and grows to the upper one before it scrolls.
struct OSTextField: View {
    let placeholder: String
    @Binding var text: String
    var keyboardType: UIKeyboardType = .default
    var autocorrect: Bool = false
    var capitalization: TextInputAutocapitalization = .never
    var lines: ClosedRange<Int>?
    var accessibilityID: String

    @FocusState private var focused: Bool

    var body: some View {
        field
            .font(OS.Font.bodyMedium)
            .foregroundColor(OS.Color.ink)
            .keyboardType(keyboardType)
            .textInputAutocapitalization(capitalization)
            .autocorrectionDisabled(!autocorrect)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: 44)
            .focused($focused)
            .osInputBorder(focused: focused)
            .accessibilityIdentifier(accessibilityID)
    }

    @ViewBuilder
    private var field: some View {
        let prompt = Text(placeholder).foregroundColor(OS.Color.grey500)
        if let lines {
            TextField(placeholder, text: $text, prompt: prompt, axis: .vertical)
                .lineLimit(lines)
        } else {
            TextField(placeholder, text: $text, prompt: prompt)
        }
    }
}

/// Bordered multi-line text editor mirroring `OSTextField`'s visual.
struct OSTextEditor: View {
    let placeholder: String
    @Binding var text: String
    var height: CGFloat = 90
    var accessibilityID: String

    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(OS.Font.bodyMedium)
                    .foregroundColor(OS.Color.grey500)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .allowsHitTesting(false)
            }

            TextEditor(text: $text)
                .font(OS.Font.bodyMedium)
                .foregroundColor(OS.Color.ink)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .focused($focused)
                .frame(height: height)
                .accessibilityIdentifier(accessibilityID)
        }
        .osInputBorder(focused: focused)
    }
}

private extension View {
    func osInputBorder(focused: Bool) -> some View {
        background(
            RoundedRectangle(cornerRadius: OS.Radius.input)
                .strokeBorder(
                    focused ? OS.Color.primary : OS.Color.controlBorder,
                    lineWidth: focused ? 2 : 1
                )
        )
    }
}

// MARK: - Dialog presentation

extension View {
    /// Presents `content` as a modal dialog near the top of the screen,
    /// with a 54% black backdrop over the whole display, 16 horizontal / 24 vertical
    /// insets, 24 corner radius and a white card.
    /// Tapping the backdrop dismisses.
    ///
    /// Uses `.fullScreenCover` rather than `.overlay` so the backdrop and
    /// dialog are anchored to the window — sections can attach this modifier
    /// without the overlay being clipped to the section's frame inside
    /// `ScrollView`. The cover's UIHostingController background is forced
    /// clear via `ClearBackgroundView` so the dialog's own backdrop is what
    /// the user sees (iOS 16.4+ has `presentationBackground(.clear)`; this
    /// works on the demo's 16.0 deployment target).
    func osDialog<DialogContent: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping () -> DialogContent
    ) -> some View {
        modifier(OSDialogModifier(isPresented: isPresented, dialog: content))
    }
}

private struct OSDialogModifier<DialogContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    @ViewBuilder var dialog: () -> DialogContent

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: $isPresented) {
            ZStack {
                OS.Color.backdrop
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { isPresented = false }

                // Top-anchored and keyboard-insensitive: a dialog that moves while
                // open desyncs XCUITest frame reporting from the rendered layout.
                VStack(spacing: 0) {
                    dialog()
                        .clipShape(RoundedRectangle(cornerRadius: OS.Radius.modal))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 24)
                    Spacer(minLength: 0)
                }
                .ignoresSafeArea(.keyboard)
            }
            .background(ClearBackgroundView())
        }
        .transaction { $0.disablesAnimations = true }
    }
}

/// UIKit bridge that walks up to the `UIHostingController`'s view and clears
/// its background so the SwiftUI `fullScreenCover` is see-through. Required on
/// iOS < 16.4 where `presentationBackground(.clear)` is unavailable.
private struct ClearBackgroundView: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        DispatchQueue.main.async {
            view.superview?.superview?.backgroundColor = .clear
        }
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
