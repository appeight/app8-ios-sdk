import UIKit
import Combine
import CoreText

class CLabelView: App8BaseView<DSL.Model.Component.Label.C>, CViewProtocol {

    private var viewModel: CLabelViewModel?
    var layoutModeId: String? { viewModel?.componentPath.split(separator: ".").last.map(String.init) }
    var layoutModeContext: App8LayoutMode? { viewModel?.service.context.layoutMode }
    private var propertiesCancellable: AnyCancellable?
    weak var materialView: MaterialView?
    let contentView = UIView()
    private let label = LineBoxLabel()

    override var intrinsicContentSource: UIView? { label }


    // MARK: - Background Color (per-property animation)
    private var backgroundColorAnimation: DSL.Model.Animation.Inline?
    private var lastBackgroundColor: UIColor??
    private var hasAppliedBackgroundColorOnce = false

    // MARK: - Text Attributes (letter-spacing / line-height)
    private var textAttributes: [NSAttributedString.Key: Any] = [:]

    /// The text style has an underline or strikethrough and letter spacing.
    private var endsDecorationAtLastGlyph = false
    /// The text as set, while its line ends are kept free of letter spacing
    /// (`syncLineEnds`); the label shows a copy marked for its width.
    private var lineEndSource: NSAttributedString?
    /// The text last given to `setLabelText`, before spans and symbols.
    private var sourceText: String?
    /// `lineEndSource` with the line ends of its unwrapped lines marked.
    private var lineEndUnwrapped: NSAttributedString?
    /// The width the label's copy was marked for.
    private var lineEndWidth: CGFloat = -1

    // MARK: - Inline span overrides (per-character-range style)
    private var currentSpans: [DSL.Model.Component.Label.Properties.Span]?
    /// Attachments of the inline symbols, reused while they do not change.
    private let inlineSymbolCache = InlineSymbols.Cache()
    private var warnedSymbols = Set<String>()
    /// `properties.numberOfLines`; wins over the text style's `numberOfLines`.
    private var propertyNumberOfLines: Int?
    /// Last applied text style, re-applied when `properties.numberOfLines` changes.
    private var currentTextModel: DSL.Model.Style.TextModel?
    /// The style's font. Not `label.font`: once attributed text is set, UIKit
    /// reports the font of its first character there (a span at offset 0).
    private var baseFont: UIFont?

    // MARK: - Manual autoshrink (binary-search shrink-to-fit)
    // UILabel.adjustsFontSizeToFitWidth is unreliable for multi-line + attributed
    // text with custom paragraph styles, so we take it over.
    private struct AutoshrinkConfig {
        let maxLines: Int  // 0 = unbounded
        let minimumScaleFactor: CGFloat
    }
    private var autoshrinkConfig: AutoshrinkConfig?
    private var autoshrinkSource: NSAttributedString?
    private var autoshrinkLastWidth: CGFloat = -1
    private var autoshrinkAppliedScale: CGFloat = 1.0

    // MARK: - Touch handling
    private var tapGesture: UITapGestureRecognizer?

    override func setup() {
        super.setup()

        // Labels default to non-interactive; enabled below if actions/triggers exist
        isUserInteractionEnabled = false

        // Don't clip — swashed/calligraphic glyphs and pronounced descenders
        // can extend beyond the label's typographic bounds, and we want them
        // visible rather than chopped at the bounding rect.
        clipsToBounds = false
        contentView.clipsToBounds = false
        label.clipsToBounds = false

        addSubview(contentView)
        contentView.cMakeEqualToSuperview()

        contentView.addSubview(label)
        label.cMakeEqualToSuperview()
        // Avoid a lone word on the last line (orphan), as system text does.
        label.lineBreakStrategy = .pushOut
    }

    // UILabel.intrinsicContentSize reports a single-line size unless
    // `preferredMaxLayoutWidth` is set, so multi-line labels (numberOfLines = 0,
    // text containing `\n`, or wrapping text) under-report their height and get
    // truncated when their container is under vertical pressure. We keep
    // `preferredMaxLayoutWidth` equal to the width the container actually grants
    // us — MEASURED via the layout engine, not guessed from the constraint graph
    // (see `syncWrapWidth`).
    override func layoutSubviews() {
        super.layoutSubviews()
        syncWrapWidth()
        syncLineEnds()
        performAutoshrinkIfNeeded()
    }

    // MARK: - Deterministic wrap width (measure, don't classify)

    private enum WrapPhase { case idle, measuring }
    private var wrapPhase: WrapPhase = .idle
    private var lastWrapContainerWidth: CGFloat = -1
    private var lastWrapNatural: CGFloat = -1
    /// Re-measures scheduled because an ancestor had no width (see `syncWrapWidth`).
    private var remeasureAfterUnsized = 0

    /// Keep `preferredMaxLayoutWidth` equal to the width our container is actually
    /// willing to give us, determined by MEASUREMENT rather than by inspecting the
    /// constraint graph.
    ///
    /// Why not inspect constraints: UIKit expresses "hug your content", "chain to
    /// your sibling" (`UIStackView`), and "size to the scrolled content"
    /// (`UIScrollView.contentLayoutGuide`) using the very same `.equal` edge and
    /// width constraints an author uses to pin a fixed width — and even realizes a
    /// label's own content-driven width as a `width == k` constraint. There is no
    /// reliable *local* way to tell an authored fixed width from a content-derived
    /// one, so any classifier eventually clamps a label to a content-driven
    /// ancestor and closes a collapse feedback loop (narrower label → narrower
    /// container → narrower clamp → …) that renders text one glyph per line — e.g.
    /// a name label in a horizontal carousel.
    ///
    /// Instead we let the constraint solver answer the only question that matters:
    /// *if this label reported its full unwrapped width, how wide would its
    /// container let it be?* If the granted width is at least the unwrapped width,
    /// nothing is constraining us — hug (single line, or wrap only at authored
    /// newlines). If it is narrower, a genuine boundary (a fixed-width stack, a
    /// vertical scroll pinned to its frame, the safe area, the window) is capping
    /// us — wrap there. Content-hugging ancestors grant us our full width and so
    /// never cap; this needs no knowledge of the surrounding topology.
    ///
    /// Driven across two layout passes so we never force a re-entrant layout:
    /// `.measuring` publishes the unwrapped width; the next pass reads what the
    /// container granted and commits it. We re-measure only when the container
    /// width or the text's unwrapped width changes, so steady state is free.
    private func syncWrapWidth() {
        // A single-line label never soft-wraps; its intrinsic width is already
        // correct and `preferredMaxLayoutWidth` would only truncate it.
        guard label.numberOfLines != 1 else { return }
        // Key the measurement cache on the width of the environment that does NOT
        // change when this label wraps — the nearest scroll frame, or the window.
        // Using our immediate superview here would be self-defeating: committing a
        // wrap shrinks our own container, which would look like a new environment
        // and re-open the measurement, oscillating between wrapped and unwrapped.
        let referenceWidth = stableReferenceWidth()

        // Hidden (this label or an ancestor up to the scroll view): there is no
        // width to measure against, and a hidden stack item still counts on its
        // stack's cross axis (UIStackView collapses only the main axis). A wrap
        // measured at zero width (one word per line) made a chip row as tall as
        // its hidden chips, and their later re-measures moved a scroll resting
        // at its end. Report the unwrapped size; measure once shown.
        if Self.measuresWhileHidden == 0, isInsideHiddenView() {
            let natural = naturalUnwrappedWidth()
            wrapPhase = .idle
            lastWrapNatural = -1
            if natural > 0.5 { setPreferredMaxWidth(natural) }
            return
        }

        // Steady-state fast path: once committed (`lastWrapNatural > 0`, reset to
        // -1 on every text change), skip the `boundingRect` measurement entirely
        // while the environment width is unchanged.
        // A committed wrap narrower than the text, while the label and every
        // ancestor up to the scroll view are now wider than that wrap, was
        // measured before its ancestors reached their final size (a screen
        // built and pushed before its first full layout): measure again. Once
        // re-measured, the narrowest ancestor equals the wrap, so this settles.
        if wrapPhase == .idle, lastWrapNatural > 0,
           label.preferredMaxLayoutWidth + 0.5 < lastWrapNatural,
           grantedWidth() > label.preferredMaxLayoutWidth + 0.5 {
            lastWrapNatural = -1
        }

        if wrapPhase == .idle, lastWrapNatural > 0,
           abs(referenceWidth - lastWrapContainerWidth) < 0.5 { return }

        let natural = naturalUnwrappedWidth()
        guard natural > 0.5 else { return }

        if wrapPhase == .idle {
            // Nothing that affects the answer changed → the committed width holds.
            if abs(referenceWidth - lastWrapContainerWidth) < 0.5,
               abs(natural - lastWrapNatural) < 0.5 { return }
            // Publish our full unwrapped width and let every ancestor re-lay out
            // against that request on the next pass — unless we're already
            // reporting it, in which case ancestor bounds already reflect the
            // grant and we can commit now.
            if abs(label.preferredMaxLayoutWidth - natural) > 0.5 {
                wrapPhase = .measuring
                setPreferredMaxWidth(natural)
                // Make sure the committing pass reaches us even when no
                // ancestor frame changes (else the label stays unwrapped).
                setNeedsLayout()
                // A label only a little wider than its container (one line
                // that needs two) keeps its frame, so no pass may come: finish
                // the measurement after this layout cycle if none did.
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.wrapPhase == .measuring else { return }
                    self.superview?.layoutIfNeeded()
                    guard self.wrapPhase == .measuring else { return }
                    self.syncWrapWidth()
                }
                return
            }
        }
        // `.measuring` (or already-at-natural): every ancestor's bounds now reflect
        // this label asking for its full unwrapped width, so the NARROWEST ancestor
        // width (below the scroll decoupling point) is the firmest boundary we are
        // actually subject to. A content-hugging chain has expanded to our full
        // width — no boundary is narrower than `natural`, so we hug. A screen-pinned
        // stack or a frame-pinned vertical scroll stays put and shows up narrower —
        // we wrap there. A floating stack that merely lets us overflow does NOT
        // fool us: the firm boundary above it is still the minimum.
        let granted = grantedWidth()
        let target = granted + 0.5 >= natural ? natural : granted
        wrapPhase = .idle
        lastWrapContainerWidth = referenceWidth
        lastWrapNatural = natural
        setPreferredMaxWidth(target)
        // Measured while an ancestor had no width yet (the first pass of a card
        // whose width comes from its container): that ancestor's content
        // showed only the insets around us, a bogus narrow boundary. Once
        // this layout cycle is over the ancestors have their widths; measure
        // again then (a few times at most).
        if hasUnsizedAncestor(), remeasureAfterUnsized < 3 {
            remeasureAfterUnsized += 1
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.hasUnsizedAncestor() || self.remeasureAfterUnsized < 3 else { return }
                self.lastWrapNatural = -1
                self.setNeedsLayout()
                self.superview?.setNeedsLayout()
            }
        } else if !hasUnsizedAncestor() {
            remeasureAfterUnsized = 0
        }
    }

    /// Set while `settleWrappingLabels` lays out a view that is about to appear.
    static var measuresWhileHidden = 0

    /// Whether this view or an ancestor below the nearest scroll view is hidden.
    private func isInsideHiddenView() -> Bool {
        var node: UIView? = self
        while let view = node, !(view is UIScrollView) {
            if view.isHidden { return true }
            node = view.superview
        }
        return false
    }

    /// Whether an ancestor up to and including the nearest scroll view has no
    /// width yet (not laid out).
    private func hasUnsizedAncestor() -> Bool {
        var node: UIView? = label.superview
        while let view = node {
            if view.bounds.width <= 0.5 { return true }
            if view is UIScrollView { return false }
            node = view.superview
        }
        return false
    }

    /// The narrowest laid-out width this label is actually subject to: the minimum
    /// `bounds.width` across the label and its ancestors, stopping BELOW the first
    /// `UIScrollView` (a scroll decouples its content's width from everything
    /// outside its frame, so ancestors beyond it do not constrain us).
    ///
    /// Read only after the label has published its full unwrapped width (the
    /// `.measuring` pass): by then every content-hugging ancestor has expanded to
    /// at least that width, so the only ancestors that remain narrower are genuine,
    /// content-independent boundaries. This is the measurement that replaces the
    /// old constraint-graph classifier — it never has to decide whether a given
    /// `.equal` constraint means "hug" or "fixed"; it just reads which ancestor
    /// refused to grow.
    private func grantedWidth() -> CGFloat {
        var minWidth = CGFloat.greatestFiniteMagnitude
        // From the label's container, not the UILabel: this runs in our own
        // `layoutSubviews`, where our frame and the content view's are already
        // the new ones but the UILabel's is still the previous one (it is set
        // when the content view lays out its subviews, after us). A label whose
        // text grew read its old, narrower width as the boundary and wrapped
        // the longer value at the width of the shorter one.
        var node: UIView? = label.superview ?? label
        while let view = node {
            if view is UIScrollView { break }
            let w = view.bounds.width
            if w > 0.5 { minWidth = min(minWidth, w) }
            node = view.superview
        }
        return minWidth == .greatestFiniteMagnitude ? label.bounds.width : minWidth
    }

    /// The width of the environment that is invariant to how THIS label wraps: the
    /// nearest ancestor scroll view's frame, or — absent a scroll — the outermost
    /// ancestor (the window / root view). Used as the measurement cache key so that
    /// re-wrapping (which shrinks our immediate container) does not re-trigger the
    /// measurement; only a genuine rotation/resize of the environment, or a text
    /// change (which resets `lastWrapNatural`), re-opens it.
    private func stableReferenceWidth() -> CGFloat {
        var node: UIView? = label
        var outermost: UIView = label
        while let view = node {
            if let scroll = view as? UIScrollView { return scroll.bounds.width }
            outermost = view
            node = view.superview
        }
        return outermost.bounds.width
    }

    /// A one-line label never wraps and hugs its whole text: no wrap width
    /// (one committed while it was still multi-line, before `numberOfLines: 1`
    /// arrived, would cap its width and cut a longer value).
    private func clearWrapWidthIfSingleLine() {
        guard label.numberOfLines == 1, label.preferredMaxLayoutWidth != 0 else { return }
        label.preferredMaxLayoutWidth = 0
        wrapPhase = .idle
        label.invalidateIntrinsicContentSize()
        invalidateIntrinsicContentSize()
    }

    /// Whether the last `setLabelText` set an attributed string.
    private var lastTextWasAttributed = false

    /// A wrapping label has a wrap width committed for its current text and
    /// environment (no measurement pending) that still matches its container.
    private var wrapIsCommitted: Bool {
        guard label.numberOfLines != 1, wrapPhase == .idle, lastWrapNatural > 0,
              abs(stableReferenceWidth() - lastWrapContainerWidth) < 0.5,
              !hasUnsizedAncestor() else { return false }
        // Still the width the label's container grants now (a cell measured at
        // its estimated size and since resized must measure again).
        let target = min(lastWrapNatural, grantedWidth())
        let preferred = label.preferredMaxLayoutWidth
        if abs(target - preferred) < 0.5 { return true }
        // A label that hugs its wrapped text (`trailing <=`, a leading-aligned
        // stack) makes its own container as narrow as its widest wrapped
        // line, so the granted width reads narrower than the committed wrap.
        // While every wrapped line still fits that width, wrapping there
        // breaks the lines in the same places: the wrap holds. (Measuring
        // again would drop the label to one line for a pass, and a scroll
        // view resting at its end would be clamped by the difference.)
        return target < preferred && usedWrapWidth(at: preferred) <= target + 0.5
    }

    /// The width of the widest line when the text wraps at `width`.
    private func usedWrapWidth(at width: CGFloat) -> CGFloat {
        let bounds = CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
        return ceil(label.textRect(forBounds: bounds, limitedToNumberOfLines: label.numberOfLines).width)
    }

    private func setPreferredMaxWidth(_ width: CGFloat) {
        guard abs(label.preferredMaxLayoutWidth - width) > 0.5 else { return }
        label.preferredMaxLayoutWidth = width
        label.invalidateIntrinsicContentSize()
        invalidateIntrinsicContentSize()
    }

    /// The width this label needs to render without SOFT-wrapping — the widest of
    /// its hard (`\n`-delimited) lines. Independent of `preferredMaxLayoutWidth`,
    /// so it is a stable reference the measurement compares its granted width
    /// against.
    private func naturalUnwrappedWidth() -> CGFloat {
        let attributed: NSAttributedString
        if let source = lineEndUnwrapped, source.length > 0 {
            // Not the label's copy: its marks depend on where it wraps.
            attributed = source
        } else if let attr = label.attributedText, attr.length > 0 {
            attributed = attr
        } else if let text = label.text, !text.isEmpty {
            attributed = NSAttributedString(string: text, attributes: [.font: label.font as Any])
        } else {
            return 0
        }
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let rect = attributed.boundingRect(
            with: unbounded,
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            context: nil
        )
        return ceil(rect.width)
    }

    func configure(viewModel: CLabelViewModel, superview: UIView? = nil, animated: Bool = true) {
        self.viewModel = viewModel

        guard let superview = superview ?? self.superview else {
            return
        }
        bindLayout(viewModel.layout, in: superview, viewRegistry: viewModel.service.componentRegistry.viewRegistry, parentComponentPath: viewModel.parentPath, keyboardService: viewModel.service.context.keyboardService, animated: animated)
        bindStyle(viewModel.style, animation: viewModel.animation)
        bindProperties(viewModel.propertiesWithVariables)
        setupTouchHandlingIfNeeded()
    }

    // MARK: - Touch Handling

    private var shouldHandleTouches: Bool {
        guard let viewModel = viewModel else { return false }
        return viewModel.component.triggers != nil || viewModel.component.actions != nil
    }

    private func setupTouchHandlingIfNeeded() {
        guard shouldHandleTouches, tapGesture == nil else { return }
        isUserInteractionEnabled = true
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)
        tapGesture = tap
    }

    @objc private func handleTap() {
        viewModel?.executeAction(for: .tap)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard shouldHandleTouches else { return }
        viewModel?.fireTrigger(.touchDown)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard shouldHandleTouches else { return }
        viewModel?.fireTrigger(.touchUp)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        guard shouldHandleTouches else { return }
        viewModel?.fireTrigger(.touchUp)
    }

    /// Subscribe to properties changes for text updates (re-resolves when variables change)
    private func bindProperties(_ propertiesPublisher: AnyPublisher<DSL.Model.Component.Label.Properties, Never>) {
        propertiesCancellable?.cancel()
        propertiesCancellable = propertiesPublisher
            .receiveOnMain()
            .sink { [weak self] properties in
                self?.applyProperties(properties)
            }
    }

    /// Apply properties to UI, resolving any {{expressions}} in text
    private func applyProperties(_ properties: DSL.Model.Component.Label.Properties) {
        // Capture spans before setLabelText so it can apply per-range overrides.
        currentSpans = properties.spans
        applyPropertyNumberOfLines(properties.numberOfLines)
        // Cache the per-property animation descriptor (if supplied via the
        // wrapped form) once per properties update.
        backgroundColorAnimation = properties.backgroundColor?.animation?.inlineOrNil
        guard !(viewModel?.service.context.layoutMode.isEnabled == true) else {
            // Show text at reduced opacity so layout structure is visible.
            // Setting text = nil collapses UILabel.intrinsicContentSize to zero,
            // which makes the label invisible in layout mode.
            // If resolved is empty (e.g. unresolvable {{item.label}} template var),
            // fall back to the raw DSL string so the label keeps non-zero intrinsic width.
            let resolved = viewModel?.resolveLocalizedToString(properties.text) ?? properties.text.rawValue
            setLabelText(resolved.isEmpty ? properties.text.rawValue : resolved)
            label.textColor = UIColor.label.withAlphaComponent(0.4)
            return
        }
        let resolved = viewModel?.resolveLocalizedToString(properties.text) ?? properties.text.rawValue
        setLabelText(resolved)
        applyBackgroundColor(properties.backgroundColor?.value)
    }

    /// Resolve and apply the background color expression. First apply is
    /// instantaneous; subsequent variable-driven changes route through
    /// `AnimationRunner` using the per-property animation descriptor (or
    /// no animation when none was supplied — matches historic behavior).
    private func applyBackgroundColor(_ expression: String?) {
        let color = expression.flatMap { resolvedExpr -> UIColor? in
            guard let resolved = viewModel?.resolvePropertyToString(resolvedExpr) else { return nil }
            return UIColor(withHexString: resolved)
        }
        // Skip when nothing changed to avoid an unnecessary animation pass.
        if let last = lastBackgroundColor, last == color { return }
        lastBackgroundColor = .some(color)
        let isFirstApply = !hasAppliedBackgroundColorOnce
        hasAppliedBackgroundColorOnce = true
        let animation = isFirstApply ? nil : backgroundColorAnimation
        AnimationRunner.run(
            animation: animation,
            additionalOptions: [.allowUserInteraction],
            viewBlock: { [self] in
                self.backgroundColor = color
            }
        )
    }

    /// Apply text to the label, using attributed string when letter-spacing,
    /// line-height, or per-range span overrides are set.
    private func setLabelText(_ text: String) {
        sourceText = text
        // Whether the label hugs its current text (its wrap width is the
        // text's full width), read before the text changes.
        let preferred = label.preferredMaxLayoutWidth
        let huggedOldText = label.numberOfLines != 1 && preferred > 0.5 && preferred + 0.5 >= naturalUnwrappedWidth()
        let hasSpans = (currentSpans?.isEmpty == false)
        let needsAttributed = !textAttributes.isEmpty || hasSpans || autoshrinkConfig != nil
        // The same text and attributes as on screen (every variable update
        // re-applies the properties, also when the label doesn't use it).
        var unchanged = false
        // Read before the text is set: a measurement committed for this text.
        let committed = wrapIsCommitted
        if !needsAttributed {
            unchanged = !lastTextWasAttributed && label.text == text
            clearLineEnds()
            label.attributedText = nil
            label.text = text
            lastTextWasAttributed = false
            autoshrinkSource = nil
        } else {
            // Bake the base font into the attributed string so that:
            // (1) autoshrink can scale every range uniformly, and
            // (2) ranges without an explicit .font still render correctly when
            //     UILabel reads from attributedText rather than `font`.
            var baseAttrs = textAttributes
            if baseFont == nil { baseFont = label.font }
            if baseAttrs[.font] == nil, let font = baseFont {
                baseAttrs[.font] = font
            }
            let attributed = NSMutableAttributedString(string: text, attributes: baseAttrs)
            if let spans = currentSpans, !spans.isEmpty {
                applySpanOverrides(spans, to: attributed)
                // After the range spans: their offsets count the text alone.
                insertInlineSymbols(spans, into: attributed, baseAttributes: baseAttrs)
            }
            // Letter spacing is space between glyphs. UIKit adds it after the
            // last glyph of a line too, and an underline or strikethrough
            // then runs past the text by that much: every line ends at its
            // last glyph. Where the lines end depends on the width, so the
            // label shows a copy marked for it (`syncLineEnds`).
            let endsLines = endsDecorationAtLastGlyph && attributed.length > 0 && autoshrinkConfig == nil
            if endsDecorationAtLastGlyph, !endsLines, attributed.length > 0 {
                // Autoshrink rescales the text per width: only the string's end.
                let last = (attributed.string as NSString).rangeOfComposedCharacterSequence(at: attributed.length - 1)
                attributed.addAttribute(.kern, value: 0, range: last)
            }
            // Autoshrink rescales its copy: compare against its unscaled source.
            unchanged = lastTextWasAttributed
                && (autoshrinkConfig != nil ? autoshrinkSource : lineEndSource ?? label.attributedText)?.isEqual(to: attributed) == true
            lastTextWasAttributed = true
            if endsLines {
                lineEndSource = attributed.copy() as? NSAttributedString
                lineEndUnwrapped = LineEnds.marked(attributed, width: LineEnds.unbounded, wrapsCharacters: false)
                syncLineEnds(force: true)
            } else {
                clearLineEnds()
                label.attributedText = attributed
            }
            if autoshrinkConfig != nil {
                autoshrinkSource = attributed.copy() as? NSAttributedString
                autoshrinkLastWidth = -1
                autoshrinkAppliedScale = 1.0
            } else {
                autoshrinkSource = nil
            }
        }
        // The text (hence its unwrapped width) changed. A wrap width committed
        // for the previous text while the label hugged it (granted ≥ natural)
        // would wrap a longer value that still fits: a total that grows from
        // "9 €" to "129 €" broke onto two lines. Widen it to the new text now;
        // `syncWrapWidth` re-measures on the next pass (forced below).
        let natural = naturalUnwrappedWidth()
        if huggedOldText, natural > label.preferredMaxLayoutWidth + 0.5 {
            // Keep hugging: the new width is committed as is, and measured
            // again once this layout cycle has given the label its new frame
            // (measuring in the same cycle reads the old, narrower frame back
            // as the boundary).
            setPreferredMaxWidth(natural)
            wrapPhase = .idle
            lastWrapNatural = natural
            lastWrapContainerWidth = stableReferenceWidth()
            setNeedsLayout()
            DispatchQueue.main.async { [weak self] in
                guard let self, abs(self.lastWrapNatural - natural) < 0.5 else { return }
                // Frames first (the new width is laid out), then the measurement.
                self.superview?.layoutIfNeeded()
                self.lastWrapNatural = -1
                self.setNeedsLayout()
                self.superview?.setNeedsLayout()
            }
        } else if unchanged, committed {
            // Same text: keep the committed wrap. Measuring again would
            // collapse a wrapping label to one line for a layout pass, so an
            // enclosing scroll view's content would be briefly short and a
            // scroll that comes to rest then would stop short of the end.
        } else {
            // Force `syncWrapWidth` to re-measure on the next layout pass
            // rather than trust its cache (a measurement in flight was for the
            // old text: start it over), and make sure that pass reaches this
            // view even when its frame does not change.
            wrapPhase = .idle
            lastWrapNatural = -1
            setNeedsLayout()
        }
        // Seed preferredMaxLayoutWidth so a multi-line label reports a sensible
        // height before the first layout pass establishes bounds; `syncWrapWidth`
        // measures the real granted width once we're laid out. A generous seed (the
        // display width) can only over-report height for a frame or two — never
        // collapse — which the measurement then corrects.
        if label.numberOfLines != 1, label.bounds.width <= 0, label.preferredMaxLayoutWidth <= 0 {
            label.preferredMaxLayoutWidth = UIScreen.main.bounds.width
        }
        clearWrapWidthIfSingleLine()
        invalidateIntrinsicContentSize()
        // If we already know our width (e.g. mid-streaming update), apply the
        // shrink right away so we don't show a one-frame oversize flash.
        if autoshrinkConfig != nil, label.bounds.width > 0 {
            performAutoshrinkIfNeeded()
        }
    }

    private func clearLineEnds() {
        guard lineEndSource != nil else { return }
        lineEndSource = nil
        lineEndUnwrapped = nil
        lineEndWidth = -1
        label.sizingText = nil
        label.accessibilityLabel = nil
    }

    /// Shows `lineEndSource` with the letter spacing removed after the last
    /// glyph of every line at the label's current width, and cut with an
    /// ellipsis that has none either when it does not fit its lines.
    private func syncLineEnds(force: Bool = false) {
        guard let source = lineEndSource else { return }
        let width = bounds.width > 0.5 ? bounds.width : LineEnds.unbounded
        guard force || abs(width - lineEndWidth) > 0.01 else { return }
        lineEndWidth = width
        let mode = currentTextModel?.lineBreakMode?.ui ?? .byTruncatingTail
        let marked = LineEnds.marked(source, width: width, wrapsCharacters: mode == .byCharWrapping)
        let cut = mode == .byTruncatingTail
            ? LineEnds.truncated(source, marked: marked, width: width, numberOfLines: label.numberOfLines)
            : nil
        // A cut text is shorter than the label's content: the size the label
        // asks for, and what assistive technologies read, stay the whole text.
        label.sizingText = cut == nil ? nil : marked
        label.accessibilityLabel = cut == nil ? nil : source.string
        let shown = cut ?? marked
        if label.attributedText?.isEqual(to: shown) != true {
            label.attributedText = shown
            invalidateIntrinsicContentSize()
        }
    }

    /// Apply each span's overrides on top of the base attributes. Out-of-range
    /// indices clamp silently. Spans win over base in their range — last span
    /// in the array wins on overlap.
    private func applySpanOverrides(
        _ spans: [DSL.Model.Component.Label.Properties.Span],
        to attributed: NSMutableAttributedString
    ) {
        let totalLength = attributed.length
        let baseSize = (baseFont ?? label.font)?.pointSize ?? 17
        let hasLetterSpacing = currentTextModel?.letterSpacing?.type == .fixed
        for span in spans where !span.isSymbol {
            guard let spanFrom = span.from, let spanTo = span.to else { continue }
            let from = max(0, min(spanFrom, totalLength))
            let to = max(from, min(spanTo, totalLength))
            guard to > from else { continue }
            let range = NSRange(location: from, length: to - from)
            var spanFont: UIFont?
            if let family = span.fontFamily, let font = UIFont(name: family, size: baseSize) {
                spanFont = font
            }
            // fontWeight / fontStyle (label.md, Spans): the range's font in that
            // weight and style; the system font takes any weight, another
            // family its bold and italic faces when it has them.
            if span.fontWeight != nil || span.fontStyle != nil {
                let font = spanFont ?? baseFont ?? label.font ?? UIFont.systemFont(ofSize: baseSize)
                spanFont = Self.font(font, weight: span.fontWeight?.uiFontWeight, italic: span.fontStyle.map { $0 == .italic })
            }
            if let spanFont {
                attributed.addAttribute(.font, value: spanFont, range: range)
            }
            if let color = viewModel?.resolveColor(span.color) {
                attributed.addAttribute(.foregroundColor, value: color, range: range)
            }
            // kerning (styles.md, Kerning): none sets 0 where no letter spacing
            // is; auto takes a kerning-none 0 away.
            switch span.kerning {
            case .none?:
                if !hasLetterSpacing { attributed.addAttribute(.kern, value: 0, range: range) }
            case .auto?:
                if !hasLetterSpacing { attributed.removeAttribute(.kern, range: range) }
            case nil: break
            }
        }
    }

    /// `font` in another weight and/or style (nil keeps it).
    static func font(_ font: UIFont, weight: UIFont.Weight?, italic: Bool?) -> UIFont {
        let isSystem = font.familyName.hasPrefix(".") || font.familyName == UIFont.systemFont(ofSize: 12).familyName
        var out = font
        if isSystem {
            let current = (font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any])?[.weight] as? CGFloat
            out = UIFont.systemFont(ofSize: font.pointSize, weight: weight ?? UIFont.Weight(current ?? UIFont.Weight.regular.rawValue))
            let wasItalic = font.fontDescriptor.symbolicTraits.contains(.traitItalic)
            if italic ?? wasItalic { out = out.italic() }
            return out
        }
        var traits = font.fontDescriptor.symbolicTraits
        if let weight { if weight.rawValue >= UIFont.Weight.semibold.rawValue { traits.insert(.traitBold) } else { traits.remove(.traitBold) } }
        if let italic { if italic { traits.insert(.traitItalic) } else { traits.remove(.traitItalic) } }
        if let descriptor = font.fontDescriptor.withSymbolicTraits(traits) { out = UIFont(descriptor: descriptor, size: font.pointSize) }
        return out
    }

    /// Inline symbols (spans with `symbol`): SF Symbol attachments sized to
    /// the font at their position and centred on its cap height.
    private func insertInlineSymbols(
        _ spans: [DSL.Model.Component.Label.Properties.Span],
        into attributed: NSMutableAttributedString,
        baseAttributes: [NSAttributedString.Key: Any]
    ) {
        let symbols = spans.compactMap { span -> InlineSymbols.Symbol? in
            guard let raw = span.symbol else { return nil }
            let name = (viewModel?.resolvePropertyToString(raw) ?? raw).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            if UIImage(systemName: name) == nil, warnedSymbols.insert(name).inserted {
                viewModel?.service.context.logger.warning("label: inline symbol '\(name)' is not an SF Symbol; drawing nothing")
            }
            return InlineSymbols.Symbol(
                name: name,
                at: span.at,
                scale: span.scale.map { CGFloat($0) }.flatMap { $0.isFinite && $0 >= 0 ? min($0, 100) : nil } ?? 1,
                color: viewModel?.resolveColor(span.color),
                weight: span.weight.map { UIFont.symbolWeight(nearest: $0.uiFontWeight.rawValue) },
                // `baseline` adds no space of its own unless `spacing` asks for it.
                spacing: span.spacing.map { CGFloat($0) }.flatMap { $0.isFinite ? max(-1, min($0, 10)) : nil }
                    ?? (span.align == .baseline ? 0 : InlineSymbols.defaultSpacing),
                baseline: span.align == .baseline
            )
        }
        guard !symbols.isEmpty else { return }
        InlineSymbols.insert(
            symbols,
            into: attributed,
            baseAttributes: baseAttributes,
            defaultColor: label.textColor ?? .label,
            cache: inlineSymbolCache
        )
    }

    override func applyStyle(
        _ style: Content.Style?,
        animated: Bool = true,
        duration: TimeInterval = 0.25,
        options: UIView.AnimationOptions = [.curveEaseInOut],
        useSpring: Bool = false
    ) {
        super.applyStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)
        applyBaseStyle(style, animated: animated, duration: duration, options: options, useSpring: useSpring)

        // Applied always, so font/size/numberOfLines are correct in layout mode too.
        if let textModel = style?.text {
            applyTextModel(textModel)
        }
    }

    /// Max lines: `properties.numberOfLines` wins over the text style's
    /// `numberOfLines`; 0 (or negative) means unlimited.
    static func effectiveNumberOfLines(property: Int?, style: Int?) -> Int? {
        guard let lines = property ?? style else { return nil }
        return max(0, lines)
    }

    private func applyPropertyNumberOfLines(_ lines: Int?) {
        guard lines != propertyNumberOfLines else { return }
        propertyNumberOfLines = lines
        lineEndWidth = -1
        if let textModel = currentTextModel {
            // Rebuilds autoshrink and paragraph attributes for the new cap too.
            applyTextModel(textModel)
        } else if let lines {
            label.numberOfLines = max(0, lines)
        } else {
            label.numberOfLines = 1  // UILabel default without a text style
        }
        lastWrapNatural = -1
        clearWrapWidthIfSingleLine()
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    private func applyTextModel(_ textModel: DSL.Model.Style.TextModel) {
        currentTextModel = textModel
        if let alignment = textModel.alignment {
            label.textAlignment = alignment.ui
        }

        // Color is skipped in layout mode; applyProperties sets a semi-transparent color instead.
        if !(viewModel?.service.context.layoutMode.isEnabled == true), let themedColor = textModel.color {
            label.textColor = themedColor.ui
        }

        label.font = textModel.resolveUIFont()
        baseFont = label.font
        DSL.Model.Style.GlyphShadow.apply(textModel.shadow?.layer, to: label.layer)
        let maxLines = Self.effectiveNumberOfLines(property: propertyNumberOfLines, style: textModel.numberOfLines) ?? 0
        label.numberOfLines = maxLines
        clearWrapWidthIfSingleLine()
        if let lineBreakMode = textModel.lineBreakMode {
            label.lineBreakMode = lineBreakMode.ui
        }
        // We take over UILabel's autoshrink because it doesn't work reliably for
        // multi-line attributed text with custom paragraph styles.
        label.adjustsFontSizeToFitWidth = false
        if textModel.adjustsFontSizeToFitWidth == true {
            let minScale = max(0.05, min(1.0, textModel.minimumScaleFactor ?? 0.5))
            autoshrinkConfig = AutoshrinkConfig(maxLines: maxLines, minimumScaleFactor: minScale)
        } else {
            autoshrinkConfig = nil
            autoshrinkSource = nil
            autoshrinkLastWidth = -1
            autoshrinkAppliedScale = 1.0
        }
        textAttributes = buildTextAttributes(for: textModel)

        // The line cap or the break mode may have changed: mark the lines again.
        lineEndWidth = -1
        // The text as given, not the label's string: that holds the inline
        // symbols' attachments, which would be inserted a second time.
        if let currentText = sourceText ?? lineEndSource?.string ?? label.attributedText?.string ?? label.text {
            // The font or attributes may have changed with the same text:
            // measure the wrap again.
            lastWrapNatural = -1
            setLabelText(currentText)
        }
    }

    /// Compute NSAttributedString attributes for letter-spacing and line-height.
    /// Returns empty when neither is configured (caller then uses plain text).
    private func buildTextAttributes(for textModel: DSL.Model.Style.TextModel) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [:]
        var halfLeading: CGFloat = 0
        // A line lower than the font's own: the glyphs overflow it by the
        // (negative) half-leading on both sides; give them room to draw.
        defer { label.verticalOverflow = max(0, -halfLeading) }

        if let kern = textModel.kernValue {
            attrs[.kern] = kern
        }

        // Underline/strikethrough are added before the `lineHeight` early-return
        // below so they survive the `.auto` case.
        if textModel.underline == true {
            attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }
        if textModel.strikethrough == true {
            attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        endsDecorationAtLastGlyph = (attrs[.kern] as? CGFloat ?? 0) != 0 && (textModel.underline == true || textModel.strikethrough == true)

        if let lineHeight = textModel.lineHeight {
            let paragraphStyle = NSMutableParagraphStyle()
            // An explicit paragraph style resets the label's line break
            // strategy to none; keep the orphan-avoiding .pushOut.
            paragraphStyle.lineBreakStrategy = .pushOut
            switch lineHeight.type {
            case .fixed:
                paragraphStyle.minimumLineHeight = lineHeight.value
                paragraphStyle.maximumLineHeight = lineHeight.value
                // Half-leading: UIKit puts the whole difference between the
                // line height and the font's own above the glyphs; the spec
                // splits it evenly above and below the font's ascent +
                // descent (as CSS does; the font's line gap is not part of
                // it), so raise the baseline by half of it. The line pitch
                // stays the same.
                // `leading: "above"`: all of it above the glyphs, UIKit's own.
                if lineHeight.leading != .above {
                    halfLeading = textModel.resolveUIFont().halfLeading(forLineHeight: lineHeight.value)
                    attrs[.baselineOffset] = halfLeading
                }
            case .multiplier:
                paragraphStyle.lineHeightMultiple = lineHeight.value
            case .interLineSpacing:
                paragraphStyle.lineSpacing = lineHeight.value
            case .fontSizeFraction:
                paragraphStyle.lineSpacing = textModel.fontSize * lineHeight.value
            case .auto:
                // No paragraph style needed
                return attrs
            }
            if let alignment = textModel.alignment {
                paragraphStyle.alignment = alignment.ui
            }
            // A paragraph style's lineBreakMode (default .byWordWrapping) wins
            // over the label's, so a line-limited label lost its ellipsis as
            // soon as it had a lineHeight. Carry the label's mode over.
            // Unlimited labels keep word wrapping.
            if (Self.effectiveNumberOfLines(property: propertyNumberOfLines, style: textModel.numberOfLines) ?? 0) > 0 {
                paragraphStyle.lineBreakMode = textModel.lineBreakMode?.ui ?? .byTruncatingTail
            }
            attrs[.paragraphStyle] = paragraphStyle
        }

        return attrs
    }

    // MARK: - Manual Autoshrink

    /// Re-runs the binary-search shrink-to-fit pass when the available width
    /// has changed. Cheap when the width is unchanged — guarded with
    /// `autoshrinkLastWidth`.
    private func performAutoshrinkIfNeeded() {
        guard let config = autoshrinkConfig, let source = autoshrinkSource else { return }
        let width = label.bounds.width
        guard width > 0.5 else { return }
        if abs(width - autoshrinkLastWidth) < 0.5 { return }
        autoshrinkLastWidth = width

        // Fast path: unscaled text already fits.
        if attributedFits(source, width: width, maxLines: config.maxLines) {
            if autoshrinkAppliedScale != 1.0 {
                autoshrinkAppliedScale = 1.0
                label.attributedText = source
            }
            return
        }

        // Binary search the largest scale that fits within the line cap.
        // 14 iterations across [minScale, 1.0] resolves to better than 1e-4 —
        // well below any visually meaningful threshold.
        var lo = config.minimumScaleFactor
        var hi: CGFloat = 1.0
        var best = config.minimumScaleFactor
        var bestFits = false
        for _ in 0..<14 {
            let mid = (lo + hi) / 2
            let candidate = scaled(source, by: mid)
            if attributedFits(candidate, width: width, maxLines: config.maxLines) {
                best = mid
                bestFits = true
                lo = mid
            } else {
                hi = mid
            }
        }
        // If nothing in the search range fits (even at minScale), pin to
        // minScale and let UILabel truncate the overflow.
        let appliedScale = bestFits ? best : config.minimumScaleFactor
        autoshrinkAppliedScale = appliedScale
        label.attributedText = scaled(source, by: appliedScale)
    }

    /// Produce a uniformly scaled copy of `source` — every `.font` run gets a
    /// proportionally smaller point size, and `.paragraphStyle` line metrics
    /// that are expressed as absolute lengths (fixed line height, line spacing)
    /// are scaled too. `lineHeightMultiple` is a ratio so it stays as-is.
    private func scaled(_ source: NSAttributedString, by scale: CGFloat) -> NSAttributedString {
        if scale >= 0.9995 { return source }
        let m = NSMutableAttributedString(attributedString: source)
        let fullRange = NSRange(location: 0, length: m.length)
        m.enumerateAttribute(.font, in: fullRange, options: []) { value, range, _ in
            if let font = value as? UIFont {
                m.addAttribute(.font, value: font.withSize(font.pointSize * scale), range: range)
            }
        }
        m.enumerateAttribute(.paragraphStyle, in: fullRange, options: []) { value, range, _ in
            guard let paragraph = value as? NSParagraphStyle,
                  let mutable = paragraph.mutableCopy() as? NSMutableParagraphStyle else { return }
            if mutable.minimumLineHeight > 0 { mutable.minimumLineHeight *= scale }
            if mutable.maximumLineHeight > 0 { mutable.maximumLineHeight *= scale }
            if mutable.lineSpacing > 0 { mutable.lineSpacing *= scale }
            m.addAttribute(.paragraphStyle, value: mutable, range: range)
        }
        InlineSymbols.scalingAttachments(of: m, by: scale)
        m.enumerateAttribute(.baselineOffset, in: fullRange, options: []) { value, range, _ in
            if let offset = value as? CGFloat, offset != 0 {
                m.addAttribute(.baselineOffset, value: offset * scale, range: range)
            }
        }
        return m
    }

    /// Returns true when laying out `attributed` at the given width fits within
    /// `maxLines` (where 0 means "no cap"). Uses NSLayoutManager directly so
    /// line counting accounts for paragraph-style line metrics and Unicode
    /// word-wrap rules — `boundingRect(...).height / lineHeight` is too crude.
    private func attributedFits(_ attributed: NSAttributedString, width: CGFloat, maxLines: Int) -> Bool {
        let cap = maxLines > 0 ? maxLines : Int.max
        let storage = NSTextStorage(attributedString: attributed)
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = 0
        container.lineBreakMode = .byWordWrapping
        manager.addTextContainer(container)
        manager.ensureLayout(for: container)

        var lineCount = 0
        var glyphIndex = 0
        let totalGlyphs = manager.numberOfGlyphs
        while glyphIndex < totalGlyphs {
            var lineRange = NSRange()
            _ = manager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: &lineRange)
            glyphIndex = NSMaxRange(lineRange)
            lineCount += 1
            if lineCount > cap { return false }
        }
        return lineCount <= cap
    }

}

// MARK: - Settling wrap widths before a measurement

extension UIView {

    /// Lays this view out until every multi-line label below it has committed
    /// the width its container grants it, so a following
    /// `systemLayoutSizeFitting` sees each label's wrapped height.
    ///
    /// A multi-line label settles its wrap width over two of its own layout
    /// passes (`CLabelView.syncWrapWidth`): the first publishes its unwrapped
    /// width, the second commits the granted one. A layout pass only reaches
    /// the label if its frame changed or it was marked, so each round marks
    /// the labels first. A self-sizing cell measured after a single pass sees
    /// one-line labels; when a fixed-height sibling (a thumbnail) is taller
    /// than that line, the cell keeps the sibling's height and the text is
    /// squeezed. Labels inside nested scroll views settle in their own cells.
    func settleWrappingLabels(passes: Int = 3) {
        // Also while this view is still hidden (an appearing stack item is
        // laid out at full size first): its labels measure as if shown.
        CLabelView.measuresWhileHidden += 1
        defer { CLabelView.measuresWhileHidden -= 1 }
        for _ in 0..<passes {
            guard Self.markWrappingLabels(in: self) else { return }
            layoutIfNeeded()
        }
    }

    /// Marks every multi-line label below `view` (not crossing into scroll
    /// views) for layout; returns whether there was any.
    /// A view was shown: its wrapping labels skipped measuring while hidden
    /// (`CLabelView.syncWrapWidth`) and measure now, at their real width.
    func remeasureWrappingLabelsAfterShowing() {
        if let labelView = self as? CLabelView, labelView.wrapsText { labelView.setNeedsLayout() }
        _ = Self.markWrappingLabels(in: self)
    }

    private static func markWrappingLabels(in view: UIView) -> Bool {
        var found = false
        for subview in view.subviews {
            if subview is UIScrollView { continue }
            if let labelView = subview as? CLabelView, labelView.wrapsText {
                labelView.setNeedsLayout()
                found = true
            }
            if markWrappingLabels(in: subview) { found = true }
        }
        return found
    }
}

extension CLabelView {
    /// Whether the label may soft-wrap (`numberOfLines != 1`).
    var wrapsText: Bool { label.numberOfLines != 1 }
}

// MARK: - StreamingUpdatable

extension CLabelView: StreamingUpdatable {

    /// Updates text and style in-place for a streaming diff hit (same id, same type).
    /// Does NOT rebind layout — constraints are preserved as-is.
    @discardableResult
    func streamingUpdate(
        component: DSL.Model.Component.`Any`,
        service: ComponentService,
        parentVariableStore: VariableStoreProtocol,
        componentPath: String,
        animated: Bool
    ) -> ComponentViewModelAbstract? {
        guard let entity = component.asEntity(),
              let vm = CLabelViewModel(
                  component: entity,
                  service: service,
                  componentPath: componentPath,
                  parentVariableStore: parentVariableStore
              ) else { return nil }

        self.viewModel = vm
        bindStyle(vm.style, animation: vm.animation)

        let currentProps = vm.currentProperties
        if animated {
            UIView.transition(with: self, duration: 0.2, options: [.transitionCrossDissolve]) {
                self.applyProperties(currentProps)
            }
        } else {
            applyProperties(currentProps)
        }
        bindProperties(vm.propertiesWithVariables)
        return vm
    }
}

extension DSL.Model.Style.TextModel.Alignment {

    var ui: NSTextAlignment {
        switch self {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        case .justified: return .justified
        case .natural: return .natural
        }
    }
}

// MARK: - ReuseRefreshable

extension CLabelView: ReuseRefreshable {
    /// Collection cell configure / reuse: apply the item's text now instead of
    /// on the next main-queue hop, so the cell is measured with the text it
    /// shows (a wrapped title decides a card's height). `isHidden`:
    /// `CommonComponentProps.refreshHiddenForReuse`.
    func refreshForReusedItem() {
        guard let viewModel else { return }
        applyProperties(viewModel.currentProperties)
    }
}

/// A label whose glyphs may overflow its line box. A fixed line height below
/// the font's natural one leaves the glyphs taller than their line; a
/// `UILabel` draws only inside its bounds and would cut them off. The label's
/// frame is `verticalOverflow` taller than its alignment rectangle on both
/// sides, so layout still sees lines × line height while the drawing has room.
/// UIKit centres the text in the bounds, so the lines do not move.
final class LineBoxLabel: UILabel {
    /// The whole text while the label shows a copy cut with an ellipsis: the
    /// label keeps asking for the size of its content, not of the cut copy
    /// (a label cut once would otherwise never ask for more room).
    var sizingText: NSAttributedString? {
        didSet {
            guard sizingText != oldValue else { return }
            invalidateIntrinsicContentSize()
        }
    }

    private static let sizer = UILabel()

    override var intrinsicContentSize: CGSize {
        guard let sizingText else { return super.intrinsicContentSize }
        let sizer = Self.sizer
        sizer.numberOfLines = numberOfLines
        sizer.preferredMaxLayoutWidth = preferredMaxLayoutWidth
        sizer.lineBreakStrategy = lineBreakStrategy
        sizer.attributedText = sizingText
        return sizer.intrinsicContentSize
    }

    var verticalOverflow: CGFloat = 0 {
        didSet {
            guard abs(verticalOverflow - oldValue) > 0.01 else { return }
            invalidateIntrinsicContentSize()
            superview?.setNeedsLayout()
            setNeedsLayout()
        }
    }

    override var alignmentRectInsets: UIEdgeInsets {
        UIEdgeInsets(top: verticalOverflow, left: 0, bottom: verticalOverflow, right: 0)
    }
}

extension UIFont {
    /// CSS half-leading of a fixed line height: half of what the line height
    /// adds to (or takes from) the font's ascent + descent. The font's line
    /// gap is not part of the content area.
    func halfLeading(forLineHeight lineHeight: CGFloat) -> CGFloat {
        (lineHeight - (ascender - descender)) / 2
    }
}

/// Where the lines of a text end at a given width, to keep letter spacing
/// between glyphs only: UIKit adds it after the last glyph of a line as well.
enum LineEnds {

    static let unbounded: CGFloat = 1_000_000

    /// `source` with no letter spacing after the last glyph of each line it
    /// has at `width`. Trailing spaces and the line break do not count: the
    /// last glyph is the last one drawn, and the spaces a wrapped line ends
    /// in take no width (UIKit counts them into the label's width).
    static func marked(_ source: NSAttributedString, width: CGFloat, wrapsCharacters: Bool) -> NSAttributedString {
        // Removing the spacing at a line's end changes what fits on it, so
        // the lines are laid out again with the marks until they hold.
        var current = source
        var ends: [Int] = []
        for _ in 0..<4 {
            let next = lineEnds(of: current, width: width, wrapsCharacters: wrapsCharacters)
            if next.map(\.last.location) == ends { break }
            ends = next.map(\.last.location)
            let copy = NSMutableAttributedString(attributedString: source)
            for end in next {
                copy.addAttribute(.kern, value: 0, range: end.last)
                var index = end.spaces.location
                while index < NSMaxRange(end.spaces) {
                    let space = (source.string as NSString).rangeOfComposedCharacterSequence(at: index)
                    var attributes = source.attributes(at: index, effectiveRange: nil)
                    attributes[.kern] = 0
                    let advance = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(
                        NSAttributedString(string: (source.string as NSString).substring(with: space), attributes: attributes)), nil, nil, nil)
                    copy.addAttribute(.kern, value: -CGFloat(advance), range: space)
                    index = NSMaxRange(space)
                }
            }
            current = copy
        }
        return current
    }

    /// `marked` cut to `numberOfLines` lines with an ellipsis that carries no
    /// letter spacing; `nil` when it fits. UIKit's own ellipsis takes the
    /// spacing of a character it replaces and the decoration runs past it.
    static func truncated(_ source: NSAttributedString, marked: NSAttributedString, width: CGFloat, numberOfLines: Int) -> NSAttributedString? {
        guard numberOfLines > 0, width < unbounded else { return nil }
        let lines = lineRanges(of: marked, width: width, wrapsCharacters: false)
        guard lines.count > numberOfLines else { return nil }
        let start = lines[numberOfLines - 1].location
        let string = source.string as NSString
        // The rest of the paragraph the last line starts.
        let paragraphEnd = string.rangeOfCharacter(from: .newlines, options: [], range: NSRange(location: start, length: string.length - start)).location
        let end = paragraphEnd == NSNotFound ? string.length : paragraphEnd
        // Ends of composed characters after `start`, each a candidate cut.
        var cuts: [Int] = []
        var index = start
        while index < end {
            index = NSMaxRange(string.rangeOfComposedCharacterSequence(at: index))
            cuts.append(min(index, end))
        }
        func line(cutAt cut: Int) -> NSAttributedString {
            var kept = cut
            while kept > start, let scalar = UnicodeScalar(string.character(at: kept - 1)), CharacterSet.whitespaces.contains(scalar) { kept -= 1 }
            let result = NSMutableAttributedString(attributedString: source.attributedSubstring(from: NSRange(location: start, length: kept - start)))
            var attributes = source.attributes(at: max(start, kept - 1), effectiveRange: nil)
            attributes[.kern] = 0
            result.append(NSAttributedString(string: "\u{2026}", attributes: attributes))
            return result
        }
        func fits(_ line: NSAttributedString) -> Bool {
            let used = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(line), nil, nil, nil)
            // Half a point of room: UIKit must not cut the line again.
            return CGFloat(used) <= width - 0.5
        }
        var low = 0, high = cuts.count   // number of composed characters kept
        while low < high {
            let middle = (low + high + 1) / 2
            if fits(line(cutAt: cuts[middle - 1])) { low = middle } else { high = middle - 1 }
        }
        let result = NSMutableAttributedString(attributedString: marked.attributedSubstring(from: NSRange(location: 0, length: start)))
        result.append(line(cutAt: low > 0 ? cuts[low - 1] : start))
        return result
    }

    /// The last drawn composed character of each line, and the spaces after
    /// it up to the line's break.
    private static func lineEnds(of text: NSAttributedString, width: CGFloat, wrapsCharacters: Bool) -> [(last: NSRange, spaces: NSRange)] {
        let string = text.string as NSString
        func isIn(_ set: CharacterSet, _ index: Int) -> Bool {
            UnicodeScalar(string.character(at: index)).map(set.contains) ?? false
        }
        return lineRanges(of: text, width: width, wrapsCharacters: wrapsCharacters).compactMap { line in
            var end = NSMaxRange(line)
            while end > line.location, isIn(.newlines, end - 1) { end -= 1 }
            var index = end - 1
            while index >= line.location, isIn(.whitespaces, index) { index -= 1 }
            guard index >= line.location else { return nil }
            let last = string.rangeOfComposedCharacterSequence(at: index)
            return (last, NSRange(location: NSMaxRange(last), length: max(0, end - NSMaxRange(last))))
        }
    }

    /// The character range of each line of `text` wrapped at `width`.
    private static func lineRanges(of text: NSAttributedString, width: CGFloat, wrapsCharacters: Bool) -> [NSRange] {
        let storage = NSTextStorage(attributedString: text)
        let all = NSRange(location: 0, length: storage.length)
        // Wrap as the label does; a truncating paragraph style (line-limited
        // labels carry one) would lay each paragraph out as one line.
        storage.enumerateAttribute(.paragraphStyle, in: all, options: []) { value, range, _ in
            let style = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? {
                let style = NSMutableParagraphStyle()
                style.lineBreakStrategy = .pushOut
                return style
            }()
            style.lineBreakMode = wrapsCharacters ? .byCharWrapping : .byWordWrapping
            storage.addAttribute(.paragraphStyle, value: style, range: range)
        }
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        var ranges: [NSRange] = []
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, _, _, glyphs, _ in
            ranges.append(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
        }
        return ranges
    }
}

extension CLabelView: AnchorTapForwarding {
    /// A tap passed through from an anchored popup's lifted anchor.
    func forwardTap() { viewModel?.executeAction(for: .tap) }
}
