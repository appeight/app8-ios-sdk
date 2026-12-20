extension DSL.Model {

    public enum ActionTrigger: String, Codable, Hashable, Sendable {
        case tap
        case longPress
        // TextField triggers
        case onTextChange
        case onSubmit           // Return on a text field (before its `tap` actions)
        case onFocus            // a text field or text view gains the focus (0.7.27)
        case onBlur             // … and loses it
        // Collection triggers
        case onItemTap
        case onRefresh
        case onLoadMore
        case onSelectionChange
        // Map triggers
        case onAnnotationTap
        case onRegionChange
        case onUserLocationUpdate
        // ScrollView triggers
        case onScrollThreshold
        // Video triggers
        case onVideoReady       // first frame displayed (AVPlayerLayer.isReadyForDisplay)
        case onVideoStart       // playback actually began (timeControlStatus -> .playing, first time)
        case onVideoPause       // playback paused
        case onVideoComplete    // played to end (non-looping)
        case onVideoLoop        // per loop cycle (AVPlayerLooper.loopCount increment)
        case onVideoStall       // buffering (timeControlStatus -> .waitingToPlayAtSpecifiedRate)
        case onVideoError       // AVPlayerItem.status == .failed
        case onTimeMark         // a marks[] boundary crossed (overlay: $markId)
        // webView triggers (0.7.27; scope `navigation`, `error`)
        case onNavigate
        case onLoad
        case onError
        case codeDetected       // a camera read a code (camera.md, Reading codes; 0.7.27)
    }

    public struct Action: Decodable, Sendable {
        let type: `Type`

        // General
        var target: String?       // Component ID or "self"

        // Function execution
        var function: String?     // Name of function to execute

        // Navigation
        var destination: String?
        var nextScreen: String?   // ID of the screen to navigate to
        var isFinal: Bool?        // Whether this completes the entire flow
        var isBack: Bool?         // Whether this is a back navigation
        var toRoot: Bool?         // With isBack: pop to the navigation-stack root ("back to list")
        var params: [String: AnyCodableValue]?  // Parameters to pass during navigation
        var presentation: PresentationStyle?    // How to present (push, sheet, fullScreen, etc.)
        var detents: [SheetDetent]?             // For native sheets: medium | large | <points> | "NN%"
        var grabber: Bool?                      // For native sheets: show the drag grabber (default true)
        var appBackground: Bool?                // A modal: draw the app background behind its screens (default true)
        var over: String?                       // A push: "tabs" pushes on the flow's stack, over the tab bar screen
        var transition: ScreenTransition?       // Custom screen transition (overrides screen/app defaults)

        // State
        var stateName: String?    // For setState action: the target state name
        var animated: Bool?       // For setState action: whether to animate (default: true)

        // Variable operations
        /// Variable name for single-variable actions. `variableName` is the
        /// documented key; `variable` decodes as an undocumented alias so a
        /// bundle behaves the same on every platform.
        @VariableNameKey var variableName: String?
        /// The `variable` alias, read only by `VariableNameKey` decoding.
        private let variable: String?
        var value: AnyCodableValue?            // Value (can contain expressions as strings)
        var key: String?                       // updateVariable on an object variable: set only this key (string/expression)
        /// incrementVariable / incrementArrayItem amount: a number or an expression (`"{{line.quantity}}"`).
        var by: AnyCodableValue?
        var matchBy: String?                   // For toggleArrayValue / incrementArrayItem: key to match when array contains objects (e.g. "id")
        var field: String?                     // For incrementArrayItem: numeric field to adjust (default "quantity")
        var updates: [String: AnyCodableValue]? // For updateMultipleVariables
        var scope: VariableScope?              // Target scope for resetVariables
        /// insertArrayItem: position (default 0, negative counts from the end).
        /// removeArrayItem: position of the element to remove.
        /// forEach: name the element's index is bound to inside `actions`.
        /// One key, read per action type, so it decodes as any JSON value.
        var index: AnyCodableValue?
        /// upsertArrayItem: where a new element goes when nothing matches (`start` | `end`, default `end`).
        var position: String?

        /// The variable an action writes.
        var targetVariable: String? { variableName }

        // Control flow
        /// forEach: the array to iterate (expression or literal array).
        var items: AnyCodableValue?
        /// forEach: name the element is bound to inside `actions` (default `item`).
        var `as`: String?
        /// forEach / with: nested actions (one action or an array).
        var actions: ActionList?
        /// with: names evaluated once and bound for `actions`.
        var values: [String: AnyCodableValue]?
        /// if: the condition, evaluated once when the action runs.
        var condition: AnyCodableValue?
        /// if: actions run when `condition` holds.
        var then: ActionList?
        /// if: actions run when `condition` does not hold (optional).
        var `else`: ActionList?

        // HTTP request
        /// request: GET (default), POST, PUT, PATCH, DELETE.
        var method: String?
        /// request: header values (strings, `{{}}` allowed).
        var headers: [String: String]?
        /// request: JSON body (object / array / expressions), sent as application/json.
        var body: AnyCodableValue?
        /// request: variable that receives `{ status, body, headers }`.
        var resultVariable: String?
        /// request: variable that follows the call from 0 to 1 (body sent, then answered). Since 0.7.27.
        /// `scope: app` keeps the call and its callbacks going when the screen is gone; `id` names it for `cancelRequest`.
        var progressVariable: String?
        /// request: "none" sends it between `App8.endSession()` and `startSession()` (sign-in). Since 0.7.27.
        var session: String?
        /// request / reloadDatasource: run on success (request: 2xx, with
        /// `response` in scope). One action or an array.
        var onSuccess: ActionList?
        /// request / reloadDatasource: run on failure (request: any other
        /// status, or status 0 for a network failure / timeout / host rejection).
        var onError: ActionList?
        /// navigation: runs when the screen cannot open, e.g. an anchored
        /// popup whose anchor is not on screen (transitions.md, Anchored popup).
        var onFailure: ActionList?

        // Operations
        /// runOperation: name in `app.operations`.
        var operation: String?
        /// patchArrayItem: fields to write.
        var set: [String: AnyCodableValue]?

        // Datasources
        /// reloadDatasource: the datasource path (`datasources/items`).
        var source: String?

        // Tab selection
        var tabIndex: Int?                         // Index of tab to select (0-based)
        var tabId: String?                         // ID of tab to select (alternative to index)
        /// selectTab: on the selected tab, pop to its root, else scroll to the top (actions.md, Select Tab). Since 0.7.27.
        var reselect: Bool?

        // Alert
        var alertTitle: String?                    // Alert title
        var alertMessage: String?                  // Alert message
        var alertActions: AlertActionList?          // Alert buttons: a list, or one object read as a list of one
        var style: LenientText?                    // showAlert: "actionSheet" (0.7.27); otherwise ignored
        var anchor: AlertAnchor?                   // showAlert actionSheet: the component it points at (0.7.27)
        var component: LenientText?                // takePhoto / startRecording / stopRecording: the camera's id (0.7.27)

        /// A text field that reads anything else as absent (a key other
        /// action types may use with another shape).
        struct LenientText: Decodable, Sendable {
            let value: String?
            init(from decoder: any Decoder) throws { value = try? decoder.singleValueContainer().decode(String.self) }
        }

        /// `anchor` of an action sheet: `{ "component": "<id>" }`, leniently.
        struct AlertAnchor: Decodable, Sendable {
            let component: String?
            private enum CodingKeys: String, CodingKey { case component }
            init(from decoder: any Decoder) throws {
                component = (try? decoder.container(keyedBy: CodingKeys.self)).flatMap { try? $0.decodeIfPresent(String.self, forKey: .component) }
            }
        }

        // Haptic
        var hapticStyle: HapticStyle?              // Feedback type: light, medium, heavy, success, warning, error, selection

        enum HapticStyle: String, Decodable, Sendable {
            case light, medium, heavy               // Impact feedback
            case success, warning, error             // Notification feedback
            case selection                           // Selection feedback
        }

        // URL
        var url: String?                            // URL to open (supports expressions)
        var urlPresentation: URLPresentation?       // How to present: external (default), sheet, fullScreen

        // openRoute (routes.md): a path, with an optional query (expression)
        var path: String?

        // flow (flows.md): the flow's id, and the step after which to look
        var flow: String?
        var from: String?

        // Emit (host event bus)
        /// Event name for `.emit` actions. Convention: dotted lowercase
        /// (e.g. `connect.tapped`). Host code filters on this.
        var name: String?
        /// Payload values support `{{var}}` interpolation in string values;
        /// non-string scalars pass through unchanged.
        var payload: [String: AnyCodableValue]?

        /// requestPermission: notifications | contacts | camera | photos | microphone (0.7.27).
        var permission: String?

        // requestNotificationPermission: what runs after the answer
        var onGranted: ActionList?
        var onDenied: ActionList?

        // capturePhoto (photos.md); `source` above is camera | library | cameraOrLibrary
        /// capturePhoto: `back` (default) or `front`.
        var camera: String?
        /// capturePhoto: width ÷ height center crop (number or expression).
        var aspectRatio: AnyCodableValue?
        /// capturePhoto: longest side in pixels (default 1600, 256…4096).
        var maxDimension: AnyCodableValue?
        /// capturePhoto: JPEG quality (default 0.8, 0.1…1).
        var quality: AnyCodableValue?
        /// capturePhoto: chooser texts `camera`, `library`, `cancel` (expressions).
        var labels: [String: String]?
        /// captureVideo: the camera stops recording after this many seconds (number or expression). Since 0.7.27.
        var maxDuration: AnyCodableValue?
        var to: AnyCodableValue?                   // seekVideo: seconds (0.7.27)
        /// capturePhoto: runs when the user closes the camera, library or chooser.
        /// openURL web flow: runs when the user closes the flow.
        var onCancel: ActionList?
        /// openURL: makes a web flow; the link start that closes it (expression). Since 0.7.27.
        var returnURL: String?
        /// openURL web flow: runs on the return, with `returned` in scope.
        var onReturn: ActionList?
        /// deletePhoto: the `photo://` or `video://` reference (expression).
        var ref: String?

        /// dismiss: the value handed to the action that opened the modal (`onResult`, 0.7.27).
        var result: AnyCodableValue?
        /// dismiss: how many modals to close, from the top (default 1, 0.7.27).
        var count: AnyCodableValue?
        /// navigation presenting a modal: runs with `result` once the modal has closed (0.7.27).
        var onResult: ActionList?

        /// readClipboard: `true` only tells which kinds the clipboard holds, without the paste prompt (0.7.27).
        var check: AnyCodableValue?

        /// wait: the delay in seconds (number or expression).
        var seconds: AnyCodableValue?
        /// wait: a name; a wait with the same id on the same screen starts again.
        var id: String?

        enum URLPresentation: String, Decodable, Sendable {
            case external   // Default: hand off to system (UIApplication.shared.open) — Safari app, Phone, Mail, etc.
            case sheet      // In-app SFSafariViewController presented as a sheet
            case fullScreen // In-app SFSafariViewController presented full screen
        }

        /// `alertActions`: an array, or a bare object read as an array of one (0.7.27).
        struct AlertActionList: Decodable, Sendable {
            let items: [AlertAction]
            init(_ items: [AlertAction]) { self.items = items }
            init(from decoder: any Decoder) throws {
                if let list = try? [AlertAction](from: decoder) { items = list }
                else { items = [try AlertAction(from: decoder)] }
            }
        }

        struct AlertAction: Decodable, Sendable {
            /// The title: text, or an expression (with `item` / `index` in an entry from `data`).
            let title: String
            let style: AlertActionStyle?
            /// An entry from a list (0.7.27): one button per element of the
            /// array this expression gives, with `item` and `index` in scope.
            let data: String?
            /// Actions to run, in order, when this alert button is tapped:
            /// `action` is one action or a list, like every other trigger.
            /// A list used to fail to decode, so a button with several
            /// actions did nothing.
            let actions: [Action]

            enum CodingKeys: String, CodingKey { case title, style, action, data }

            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                title = try c.decode(String.self, forKey: .title)
                // An unknown style is read as default rather than dropping the alert.
                style = (try? c.decodeIfPresent(String.self, forKey: .style)).flatMap { AlertActionStyle(rawValue: $0) }
                data = try? c.decodeIfPresent(String.self, forKey: .data)
                if let list = try? c.decodeIfPresent([Action].self, forKey: .action) {
                    actions = list
                } else {
                    actions = try c.decodeIfPresent(Action.self, forKey: .action).map { [$0] } ?? []
                }
            }

            enum AlertActionStyle: String, Decodable, Sendable {
                case `default`, cancel, destructive
            }
        }

        enum `Type`: String, Decodable, Sendable {
            case navigation
            case dismiss                  // Dismiss modal presentation
            case executeFunction
            case complete
            case completeFlow             // Complete flow and transition to destination
            case setState
            case selectTab                // Switch to a different tab

            // Variable actions
            case updateVariable           // Set single variable value
            case incrementVariable        // Add numeric amount to variable
            case toggleArrayValue         // Add/remove value from array
            case appendToArray            // Append value to end of array variable
            case incrementArrayItem       // Add `by` to a numeric field of the object matched by `matchBy`; inserts / removes it
            case insertArrayItem          // Insert `value` at `index` (default 0; negative counts from the end)
            case upsertArrayItem          // Replace the element matched by `matchBy`, else add it
            case removeArrayItem          // Remove elements matched by `matchBy`/`value`, or the one at `index`
            case updateMultipleVariables  // Batch update multiple variables
            case resetVariables           // Reset variables to initial values

            // Focus actions
            case focus                    // Focus a specific component by ID
            case focusNext                // Focus next focusable component
            case focusPrevious            // Focus previous focusable component
            case dismissKeyboard          // Resign first responder / dismiss keyboard

            // Alert
            case showAlert                // Show a native UIAlertController

            // Haptic feedback
            case haptic                   // Trigger haptic feedback
            case requestReview            // Ask the system for its review prompt (it decides whether it shows)

            // URL
            case openURL                  // Open a URL in Safari/system handler
            case openRoute                // Navigate by one of the app's routes (routes.md)
            case flow                     // Show the first step of a flow whose `when` holds (flows.md)

            // Host event bus — engine forwards `name` + `payload` to subscribers
            // registered via `App8.Instance.subscribe(...)`. The engine itself
            // does nothing else; the host is expected to handle it.
            case emit

            // Control flow
            case forEach                  // Run `actions` once per element of `items`
            case with                     // Bind `values` as names, then run `actions`
            case `if`                     // Run `then` when `condition` holds, else `else`

            // A type this engine does not know (a newer DSL): decoded as an inert
            // action that runs nothing, so the rest of the list and the screen work.
            case unknown

            init(from decoder: any Decoder) throws {
                let raw = try decoder.singleValueContainer().decode(String.self)
                if let known = Self(rawValue: raw) {
                    self = known
                    return
                }
                let path = decoder.codingPath.dropLast().map(\.stringValue).joined(separator: ".")
                (decoder.userInfo[.app8Logger] as? A8Log)?.warning("Unknown action type '\(raw)'\(path.isEmpty ? "" : " at \(path)"): skipped")
                self = .unknown
            }

            // HTTP + datasources
            case request                  // HTTP request; `onSuccess` / `onError` see `response`
            case runOperation             // Run an operation of `app.operations`; callbacks see `result` and `response`
            case reloadQuery              // Load a query variable's first page again
            case loadMore                 // Load a query variable's next page
            case patchArrayItem           // Write the `set` fields of the items matched by `matchBy`
            case reloadDatasource         // Refetch `source` and update every variable bound to it
            case cancelRequest            // Stop the running `request` with `id` (0.7.27)

            // Notification permission: system prompt once, then onGranted / onDenied
            case requestNotificationPermission
            case requestPermission        // One permission's system prompt; onSuccess / onError (0.7.27)
            case openSettings             // The app's page in Settings (0.7.27)

            // Photos (photos.md): camera / library into a stored `photo://` reference
            case capturePhoto
            case captureVideo
            case takePhoto                // The camera component's photo (camera.md, 0.7.27)
            case startRecording           // The camera component's recording (camera.md, 0.7.27)
            case stopRecording
            case seekVideo                // Move a video component (video.md, Position and control; 0.7.27)
            case deletePhoto

            // System (actions.md, 0.7.27)
            case copyToClipboard          // `value` onto the system clipboard
            case share                    // System share sheet with `items`; onSuccess / onCancel
            case wait                     // `then` after `seconds`; same `id` restarts
            case readClipboard            // The clipboard's text, link and picture; onSuccess sees `clipboard` (0.7.27)
            case importImage              // A picture from an https address into the photo store; onSuccess sees `photo` (0.7.27)

            /// Variable-store actions run by `VariableActionHandler`.
            var isVariableAction: Bool {
                switch self {
                case .updateVariable, .incrementVariable, .toggleArrayValue, .appendToArray,
                     .incrementArrayItem, .insertArrayItem, .upsertArrayItem, .removeArrayItem, .patchArrayItem,
                     .updateMultipleVariables, .resetVariables:
                    return true
                default:
                    return false
                }
            }
        }

        /// Presentation style for navigation
        enum PresentationStyle: String, Decodable, Sendable {
            case push          // Default hierarchical navigation
            case sheet         // iOS sheet with detents (default modal)
            case fullScreen    // Full screen modal
            case formSheet     // Smaller sheet (iPad optimized)
            case pageSheet     // Page sheet
            case crossDissolve // Full screen modal with fade transition

            /// Convert to ModalPresentationStyle for NavigationRequest
            var toModalPresentationStyle: ModalPresentationStyle {
                switch self {
                case .push:           return .sheet  // Fallback, shouldn't be used
                case .sheet:          return .sheet
                case .fullScreen:     return .fullScreen
                case .formSheet:      return .formSheet
                case .pageSheet:      return .pageSheet
                case .crossDissolve:  return .crossDissolve
                }
            }
        }

        /// A resting height for a native sheet (`UISheetPresentationController`).
        /// DSL forms: `"medium"` · `"large"` · a number (fixed points) · `"NN%"`
        /// (fraction of the largest available height). Several may be supplied so
        /// the sheet can be dragged between them.
        public enum SheetDetent: Decodable, Sendable, Equatable {
            case medium             // system ~half height
            case large              // system full height
            case fixed(Double)      // absolute height in points
            case fraction(Double)   // 0…1 of the largest detent height
            case content            // as tall as the screen's content, following it (0.7.27)

            public init(from decoder: any Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let number = try? c.decode(Double.self) {
                    self = .fixed(number)
                    return
                }
                let raw = (try? c.decode(String.self)) ?? "large"
                let s = raw.trimmingCharacters(in: .whitespaces)
                switch s.lowercased() {
                case "medium": self = .medium
                case "large":  self = .large
                case "content": self = .content
                default:
                    if s.hasSuffix("%"), let pct = Double(s.dropLast()) {
                        self = .fraction(pct / 100)
                    } else if let n = Double(s) {
                        self = .fixed(n)
                    } else {
                        self = .large
                    }
                }
            }
        }

        /// Scope for variable operations
        enum VariableScope: String, Decodable, Sendable {
            case component  // Local component variables only
            case screen     // Screen-level variables
            case app        // App-level variables
            case all        // All scopes
        }
    }
}

extension DSL.Model {
    /// Decodes `variableName`, falling back to the sibling `variable` key.
    @propertyWrapper
    public struct VariableNameKey: Decodable, Sendable {
        public var wrappedValue: String?
        public init(wrappedValue: String?) { self.wrappedValue = wrappedValue }
    }
}

extension KeyedDecodingContainer {
    /// Synthesized `Action` decoding calls this for `variableName`: the
    /// documented key wins, then the `variable` alias, else nil.
    func decode(_ type: DSL.Model.VariableNameKey.Type, forKey key: Key) throws -> DSL.Model.VariableNameKey {
        if let name = try decodeIfPresent(String.self, forKey: key) {
            return .init(wrappedValue: name)
        }
        if let alias = Key(stringValue: "variable"), let name = try decodeIfPresent(String.self, forKey: alias) {
            return .init(wrappedValue: name)
        }
        return .init(wrappedValue: nil)
    }
}
