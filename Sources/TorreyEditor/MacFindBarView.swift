//
//  MacFindBarView.swift
//  TorreyEditor
//
//  Native AppKit Find & Replace bar hosted in `NSScrollView.findBarView`,
//  working uniformly across Text, Highlight, Render, and Lists modes.
//

#if os(macOS)
import AppKit

/// Native AppKit Find & Replace bar with expandable Replace row, Match Case / Whole Word
/// toggles, match count badge, keyboard shortcuts, focus retention, and VoiceOver support.
@MainActor
final class MacFindBarView: NSView, NSTextFieldDelegate {

    // MARK: - Callbacks

    var onQueryChange: ((String) -> Void)?
    var onReplacementChange: ((String) -> Void)?
    var onToggleReplaceVisible: ((Bool) -> Void)?
    var onToggleCaseSensitive: ((Bool) -> Void)?
    var onToggleWholeWord: ((Bool) -> Void)?
    var onFindNext: (() -> Void)?
    var onFindPrevious: (() -> Void)?
    var onReplace: (() -> Void)?
    var onReplaceAndFind: (() -> Void)?
    var onReplaceAll: (() -> Void)?
    var onClose: (() -> Void)?
    var onHeightChange: (() -> Void)?

    // MARK: - Controls (internal for tests)

    let replaceToggleButton = NSButton()
    let findField = FindBarTextField()
    let caseSensitiveButton = NSButton()
    let wholeWordButton = NSButton()
    let countLabel = NSTextField(labelWithString: "")
    let previousButton = NSButton()
    let nextButton = NSButton()
    let doneButton = NSButton()

    let replaceRow = NSStackView()
    let replaceField = FindBarTextField()
    let replaceButton = NSButton()
    let replaceAndFindButton = NSButton()
    let replaceAllButton = NSButton()

    private let backdrop = NSVisualEffectView()
    private let separator = NSBox()
    private let mainStack = NSStackView()
    private let findRow = NSStackView()
    private let replaceLeadingSpacer = NSView()

    private var isSynchronizingFields = false
    private(set) var showsReplaceRow = false
    private var editorIsEditable = true

    static let findOnlyHeight: CGFloat = 36
    static let findAndReplaceHeight: CGFloat = 68

    var preferredHeight: CGFloat {
        (showsReplaceRow && editorIsEditable) ? Self.findAndReplaceHeight : Self.findOnlyHeight
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: preferredHeight)
    }

    // MARK: - Init

    override init(frame frameRect: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: max(480, frameRect.width), height: Self.findOnlyHeight))
        autoresizingMask = [.width]
        setAccessibilityElement(false)
        setAccessibilityIdentifier("findBarView")
        setupViews()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupViews() {
        backdrop.material = .headerView
        backdrop.blendingMode = .withinWindow
        backdrop.state = .active
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        addSubview(backdrop)

        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        // Row 1: Find
        replaceToggleButton.bezelStyle = .accessoryBarAction
        replaceToggleButton.isBordered = false
        replaceToggleButton.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Show Replace")
        replaceToggleButton.imagePosition = .imageOnly
        replaceToggleButton.target = self
        replaceToggleButton.action = #selector(toggleReplaceClicked)
        replaceToggleButton.toolTip = "Show Replace (⌥⌘F)"
        replaceToggleButton.setAccessibilityIdentifier("findReplaceToggleButton")
        replaceToggleButton.setAccessibilityLabel("Show Replace")
        replaceToggleButton.widthAnchor.constraint(equalToConstant: 20).isActive = true

        configureTextField(findField, placeholder: "Find", identifier: "findSearchField", label: "Find")
        findField.delegate = self

        caseSensitiveButton.title = "Aa"
        caseSensitiveButton.font = .systemFont(ofSize: 11, weight: .medium)
        caseSensitiveButton.bezelStyle = .accessoryBarAction
        caseSensitiveButton.setButtonType(.pushOnPushOff)
        caseSensitiveButton.target = self
        caseSensitiveButton.action = #selector(caseSensitiveClicked)
        caseSensitiveButton.toolTip = "Match Case"
        caseSensitiveButton.setAccessibilityIdentifier("findCaseSensitiveButton")
        caseSensitiveButton.setAccessibilityLabel("Match Case")

        wholeWordButton.title = "ab"
        if let sym = NSImage(systemSymbolName: "text.word.spacing", accessibilityDescription: "Whole Word") {
            wholeWordButton.image = sym
            wholeWordButton.imagePosition = .imageOnly
            wholeWordButton.title = ""
        } else {
            wholeWordButton.font = .systemFont(ofSize: 11, weight: .medium)
        }
        wholeWordButton.bezelStyle = .accessoryBarAction
        wholeWordButton.setButtonType(.pushOnPushOff)
        wholeWordButton.target = self
        wholeWordButton.action = #selector(wholeWordClicked)
        wholeWordButton.toolTip = "Whole Word"
        wholeWordButton.setAccessibilityIdentifier("findWholeWordButton")
        wholeWordButton.setAccessibilityLabel("Whole Word")

        countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        countLabel.textColor = .secondaryLabelColor
        countLabel.alignment = .right
        countLabel.lineBreakMode = .byTruncatingTail
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.setAccessibilityIdentifier("findMatchCountLabel")

        previousButton.bezelStyle = .accessoryBarAction
        previousButton.image = NSImage(systemSymbolName: "chevron.up", accessibilityDescription: "Previous Match")
        previousButton.imagePosition = .imageOnly
        previousButton.target = self
        previousButton.action = #selector(previousClicked)
        previousButton.toolTip = "Previous Match (⇧⌘G)"
        previousButton.setAccessibilityIdentifier("findPreviousButton")
        previousButton.setAccessibilityLabel("Previous Match")

        nextButton.bezelStyle = .accessoryBarAction
        nextButton.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Next Match")
        nextButton.imagePosition = .imageOnly
        nextButton.target = self
        nextButton.action = #selector(nextClicked)
        nextButton.toolTip = "Next Match (⌘G)"
        nextButton.setAccessibilityIdentifier("findNextButton")
        nextButton.setAccessibilityLabel("Next Match")

        doneButton.title = "Done"
        doneButton.bezelStyle = .rounded
        doneButton.controlSize = .small
        doneButton.target = self
        doneButton.action = #selector(doneClicked)
        doneButton.toolTip = "Close Find Bar (Esc)"
        doneButton.setAccessibilityIdentifier("findDoneButton")
        doneButton.setAccessibilityLabel("Done")

        findRow.orientation = .horizontal
        findRow.alignment = .centerY
        findRow.spacing = 6
        for view in [replaceToggleButton, findField, caseSensitiveButton, wholeWordButton,
                     countLabel, previousButton, nextButton, doneButton] {
            findRow.addArrangedSubview(view)
        }
        findRow.heightAnchor.constraint(equalToConstant: 24).isActive = true

        // Row 2: Replace
        replaceLeadingSpacer.translatesAutoresizingMaskIntoConstraints = false
        replaceLeadingSpacer.widthAnchor.constraint(equalToConstant: 20).isActive = true

        configureTextField(replaceField, placeholder: "Replace", identifier: "findReplaceField", label: "Replace")
        replaceField.delegate = self

        replaceButton.title = "Replace"
        replaceButton.bezelStyle = .rounded
        replaceButton.controlSize = .small
        replaceButton.target = self
        replaceButton.action = #selector(replaceClicked)
        replaceButton.toolTip = "Replace Current Match"
        replaceButton.setAccessibilityIdentifier("findReplaceButton")
        replaceButton.setAccessibilityLabel("Replace")

        replaceAndFindButton.title = "Replace & Find"
        replaceAndFindButton.bezelStyle = .rounded
        replaceAndFindButton.controlSize = .small
        replaceAndFindButton.target = self
        replaceAndFindButton.action = #selector(replaceAndFindClicked)
        replaceAndFindButton.toolTip = "Replace and Find Next (Return)"
        replaceAndFindButton.setAccessibilityIdentifier("findReplaceAndFindButton")
        replaceAndFindButton.setAccessibilityLabel("Replace and Find Next")

        replaceAllButton.title = "All"
        replaceAllButton.bezelStyle = .rounded
        replaceAllButton.controlSize = .small
        replaceAllButton.target = self
        replaceAllButton.action = #selector(replaceAllClicked)
        replaceAllButton.toolTip = "Replace All Matches"
        replaceAllButton.setAccessibilityIdentifier("findReplaceAllButton")
        replaceAllButton.setAccessibilityLabel("Replace All")

        replaceRow.orientation = .horizontal
        replaceRow.alignment = .centerY
        replaceRow.spacing = 6
        for view in [replaceLeadingSpacer, replaceField, replaceButton, replaceAndFindButton, replaceAllButton] {
            replaceRow.addArrangedSubview(view)
        }
        replaceRow.heightAnchor.constraint(equalToConstant: 24).isActive = true
        replaceRow.isHidden = true

        mainStack.orientation = .vertical
        mainStack.alignment = .leading
        mainStack.spacing = 6
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        mainStack.addArrangedSubview(findRow)
        mainStack.addArrangedSubview(replaceRow)
        addSubview(mainStack)

        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),

            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            separator.heightAnchor.constraint(equalToConstant: 1),

            mainStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            mainStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            mainStack.topAnchor.constraint(equalTo: topAnchor, constant: 6),

            findRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            replaceRow.widthAnchor.constraint(equalTo: mainStack.widthAnchor),
            findField.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
            replaceField.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
        ])

        findField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        replaceField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        updateKeyViewLoop()
    }

    private func configureTextField(_ field: FindBarTextField, placeholder: String, identifier: String, label: String) {
        field.placeholderString = placeholder
        field.isBezeled = true
        field.bezelStyle = .roundedBezel
        field.controlSize = .small
        field.font = .systemFont(ofSize: 12)
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.lineBreakMode = .byClipping
        field.focusRingType = .default
        field.setAccessibilityIdentifier(identifier)
        field.setAccessibilityLabel(label)
    }

    // MARK: - State Application

    func apply(state: FindState, isEditable: Bool) {
        let oldHeight = preferredHeight
        editorIsEditable = isEditable
        showsReplaceRow = state.isReplaceVisible && isEditable

        isSynchronizingFields = true
        if findField.stringValue != state.query {
            findField.stringValue = state.query
        }
        if replaceField.stringValue != state.replacement {
            replaceField.stringValue = state.replacement
        }
        isSynchronizingFields = false

        replaceToggleButton.isHidden = !isEditable
        replaceToggleButton.image = NSImage(
            systemSymbolName: showsReplaceRow ? "chevron.down" : "chevron.right",
            accessibilityDescription: showsReplaceRow ? "Hide Replace" : "Show Replace"
        )
        replaceToggleButton.setAccessibilityLabel(showsReplaceRow ? "Hide Replace" : "Show Replace")
        replaceToggleButton.toolTip = showsReplaceRow ? "Hide Replace" : "Show Replace (⌥⌘F)"

        replaceRow.isHidden = !showsReplaceRow
        caseSensitiveButton.state = state.options.caseSensitive ? .on : .off
        wholeWordButton.state = state.options.wholeWord ? .on : .off

        // Match counter text
        if state.query.isEmpty {
            countLabel.stringValue = ""
            countLabel.textColor = .secondaryLabelColor
        } else if state.matchCount == 0 {
            countLabel.stringValue = "No results"
            countLabel.textColor = .systemRed
        } else if let idx = state.currentMatchIndex {
            countLabel.stringValue = "\(idx + 1) of \(state.matchCount)"
            countLabel.textColor = .secondaryLabelColor
        } else {
            countLabel.stringValue = state.matchCount == 1 ? "1 match" : "\(state.matchCount) matches"
            countLabel.textColor = .secondaryLabelColor
        }

        // Preserve keyboard focus inside the Find bar before disabling a focused button.
        let navEnabled = state.matchCount > 0
        retainFocusIfDisabling([
            (previousButton, navEnabled),
            (nextButton, navEnabled),
            (replaceButton, state.canReplace),
            (replaceAndFindButton, state.canReplace),
            (replaceAllButton, state.canReplaceAll),
        ])

        previousButton.isEnabled = navEnabled
        nextButton.isEnabled = navEnabled
        replaceButton.isEnabled = state.canReplace
        replaceAndFindButton.isEnabled = state.canReplace
        replaceAllButton.isEnabled = state.canReplaceAll

        updateKeyViewLoop()

        let newHeight = preferredHeight
        if abs(newHeight - oldHeight) > 0.5 || abs(frame.size.height - newHeight) > 0.5 {
            frame.size.height = newHeight
            invalidateIntrinsicContentSize()
            onHeightChange?()
        }
    }

    private func retainFocusIfDisabling(_ pairs: [(NSButton, Bool)]) {
        guard let window, let responder = window.firstResponder as? NSView else { return }
        for (button, willEnable) in pairs where !willEnable && (responder === button || responder.isDescendant(of: button)) {
            let fallback: NSTextField = showsReplaceRow ? replaceField : findField
            window.makeFirstResponder(fallback)
            return
        }
    }

    private func updateKeyViewLoop() {
        var chain: [NSView] = []
        if !replaceToggleButton.isHidden { chain.append(replaceToggleButton) }
        chain.append(contentsOf: [findField, caseSensitiveButton, wholeWordButton, previousButton, nextButton, doneButton])
        if !replaceRow.isHidden {
            chain.append(contentsOf: [replaceField, replaceButton, replaceAndFindButton, replaceAllButton])
        }
        for i in chain.indices {
            chain[i].nextKeyView = chain[(i + 1) % chain.count]
        }
    }

    // MARK: - Focus Helpers

    func focusFindField(selectAll: Bool = true) {
        guard let window else { return }
        window.makeFirstResponder(findField)
        if selectAll {
            findField.currentEditor()?.selectAll(nil)
        }
    }

    func focusReplaceField(selectAll: Bool = true) {
        guard let window, !replaceRow.isHidden else {
            focusFindField(selectAll: selectAll)
            return
        }
        window.makeFirstResponder(replaceField)
        if selectAll {
            replaceField.currentEditor()?.selectAll(nil)
        }
    }

    /// True if the window's current first responder is inside this Find bar.
    var containsFirstResponder: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder === self || responder.isDescendant(of: self)
    }

    /// Posts a polite VoiceOver announcement for search/replace feedback.
    func announce(_ message: String) {
        guard !message.isEmpty else { return }
        NSAccessibility.post(
            element: self,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        guard !isSynchronizingFields, let field = obj.object as? NSTextField else { return }
        // Do not run live search/replace updates mid-IME composition.
        if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
        if field === findField {
            onQueryChange?(field.stringValue)
        } else if field === replaceField {
            onReplacementChange?(field.stringValue)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onClose?()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
            if control === findField {
                if flags.contains(.shift) {
                    onFindPrevious?()
                } else {
                    onFindNext?()
                }
                return true
            }
            if control === replaceField {
                if flags.contains(.command) {
                    onReplaceAll?()
                } else if flags.contains(.option) {
                    onReplace?()
                } else {
                    onReplaceAndFind?()
                }
                return true
            }
        }
        return false
    }

    // MARK: - Actions

    @objc private func toggleReplaceClicked() {
        onToggleReplaceVisible?(!showsReplaceRow)
    }

    @objc private func caseSensitiveClicked() {
        onToggleCaseSensitive?(caseSensitiveButton.state == .on)
    }

    @objc private func wholeWordClicked() {
        onToggleWholeWord?(wholeWordButton.state == .on)
    }

    @objc private func previousClicked() {
        onFindPrevious?()
    }

    @objc private func nextClicked() {
        onFindNext?()
    }

    @objc private func doneClicked() {
        onClose?()
    }

    @objc private func replaceClicked() {
        onReplace?()
    }

    @objc private func replaceAndFindClicked() {
        onReplaceAndFind?()
    }

    @objc private func replaceAllClicked() {
        onReplaceAll?()
    }
}

/// Text field configured for literal Find/Replace input (no smart quotes, dashes, or text substitution).
@MainActor
final class FindBarTextField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok, let editor = currentEditor() as? NSTextView {
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
        }
        return ok
    }
}
#endif
