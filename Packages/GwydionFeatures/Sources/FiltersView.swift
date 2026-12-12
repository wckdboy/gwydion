import GwydionCore
import GwydionDesignSystem
import GwydionEditions
import SwiftUI

/// Settings → Filters (issue #17): smart rule switches, keyword rules and muted sources and authors.
/// Every rule labels, collapses or moves items to Filtered; nothing is ever deleted. Changes apply to the
/// next edition, never to the active one (a frozen snapshot).
struct FiltersView: View {
    let model: AppModel
    @Bindable var preferences: ReadingPreferences

    init(model: AppModel) {
        self.model = model
        self.preferences = model.preferences
    }

    private var rules: FilterRuleSet { preferences.filterRules }

    var body: some View {
        Form {
            Group {
                Section {
                    Text("Filters label, collapse or move items to Filtered. They never delete anything, and changes apply to the next edition you start.", bundle: .module)
                        .font(.footnote)
                        .foregroundStyle(GwydionColor.muted)
                }
                ForEach(SmartRuleKind.allCases) { kind in
                    SmartRuleSection(kind: kind, rule: smartBinding(kind), isFirst: kind == SmartRuleKind.allCases.first)
                }
                keywordSection
                mutedSection
            }
            .glassRows()
        }
        .gwydionBackdrop()
        .navigationTitle(Text("Filters", bundle: .module))
    }

    private func smartBinding(_ kind: SmartRuleKind) -> Binding<SmartFilterRule> {
        Binding(
            get: { preferences.filterRules.smartRule(kind) },
            set: { preferences.filterRules.setSmartRule($0) }
        )
    }

    private func sourceTitle(_ id: String) -> String? { model.sourcesByID[id]?.title }

    // MARK: Keywords

    private var keywordSection: some View {
        Section {
            ForEach(rules.keywordRules) { rule in
                NavigationLink {
                    KeywordRuleEditor(rule: rule) { updated in
                        preferences.filterRules.upsert(updated)
                    } delete: {
                        preferences.filterRules.remove(id: rule.id)
                    }
                } label: {
                    keywordRow(rule)
                }
            }
            .onDelete { offsets in
                let ids = offsets.map { rules.keywordRules[$0].id }
                for id in ids { preferences.filterRules.remove(id: id) }
            }
            NavigationLink {
                KeywordRuleEditor(rule: nil) { preferences.filterRules.upsert($0) }
            } label: {
                Label(LocalizedStringResource("Add keyword rule", bundle: .module), systemImage: "plus")
                    .frame(minHeight: GwydionSpacing.touchTarget)
            }
            .accessibilityIdentifier("add-keyword-rule")
        } header: {
            Text("Keywords", bundle: .module)
        } footer: {
            Text("Matching ignores upper and lower case. Swipe a rule to remove it.", bundle: .module)
        }
    }

    private func keywordRow(_ rule: SmartFilterRule) -> some View {
        VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
            HStack(spacing: GwydionSpacing.xs) {
                if case let .keywords(keyword) = rule.condition {
                    Text(verbatim: keyword.keywords.joined(separator: ", "))
                        .font(.body.weight(.medium))
                        .foregroundStyle(GwydionColor.ink)
                }
                Spacer(minLength: GwydionSpacing.xs)
                if rule.isEnabled {
                    Text(verbatim: FilterRuleText.actionName(rule.action)).font(.caption).foregroundStyle(GwydionColor.muted)
                } else {
                    Text("Off", bundle: .module).font(.caption).foregroundStyle(GwydionColor.muted)
                }
            }
            Text(verbatim: FilterRuleText.effect(rule, sourceTitle: sourceTitle))
                .font(.footnote)
                .foregroundStyle(GwydionColor.muted)
        }
        .padding(.vertical, GwydionSpacing.xxs)
    }

    // MARK: Muted sources and authors

    private var mutedSection: some View {
        let muted = rules.mutedSourceRules + rules.mutedAuthorRules
        return Section {
            if muted.isEmpty {
                Text("Nothing muted. Use Mute source or Mute author on an item in Today.", bundle: .module)
                    .font(.footnote)
                    .foregroundStyle(GwydionColor.muted)
            }
            ForEach(muted) { rule in
                HStack(spacing: GwydionSpacing.s) {
                    VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                        mutedTitle(rule)
                        Text(verbatim: FilterRuleText.effect(rule, sourceTitle: sourceTitle))
                            .font(.footnote)
                            .foregroundStyle(GwydionColor.muted)
                    }
                    Spacer(minLength: GwydionSpacing.xs)
                    Button {
                        preferences.filterRules.remove(id: rule.id)
                    } label: {
                        Label(LocalizedStringResource("Unmute", bundle: .module), systemImage: "speaker.wave.2")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: GwydionSpacing.touchTarget, minHeight: GwydionSpacing.touchTarget)
                    }
                    .buttonStyle(.borderless)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAction(named: Text("Unmute", bundle: .module)) { preferences.filterRules.remove(id: rule.id) }
            }
            .onDelete { offsets in
                let ids = offsets.map { muted[$0].id }
                for id in ids { preferences.filterRules.remove(id: id) }
            }
        } header: {
            Text("Muted sources and authors", bundle: .module)
        } footer: {
            Text("Muted items move to Filtered. Nothing is deleted, and unmuting applies to the next edition.", bundle: .module)
        }
    }

    @ViewBuilder
    private func mutedTitle(_ rule: SmartFilterRule) -> some View {
        switch rule.condition {
        case let .mutedSource(sourceID):
            Label {
                if let title = sourceTitle(sourceID) {
                    Text(verbatim: title)
                } else {
                    Text("Removed source", bundle: .module)
                }
            } icon: {
                Image(systemName: "dot.radiowaves.up.forward")
            }
            .font(.body.weight(.medium))
            .foregroundStyle(GwydionColor.ink)
        case let .mutedAuthor(name, _):
            Label { Text(verbatim: name) } icon: { Image(systemName: "person") }
                .font(.body.weight(.medium))
                .foregroundStyle(GwydionColor.ink)
        default:
            EmptyView()
        }
    }
}

/// One smart rule: a switch with its plain-language effect, then (when on) its action and options.
private struct SmartRuleSection: View {
    let kind: SmartRuleKind
    @Binding var rule: SmartFilterRule
    let isFirst: Bool
    @ScaledMetric(relativeTo: .body) private var iconWidth: CGFloat = 24
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Section {
            Toggle(isOn: $rule.isEnabled) {
                HStack(alignment: .firstTextBaseline, spacing: GwydionSpacing.s) {
                    // The glyph is decorative: at accessibility sizes it gives its width to the title, which
                    // would otherwise break mid-word ("Dupli-cates") beside the switch.
                    if !dynamicTypeSize.isAccessibilitySize {
                        Image(systemName: FilterRuleText.symbol(kind))
                            .foregroundStyle(GwydionColor.ink)
                            .frame(width: iconWidth)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: GwydionSpacing.xxs) {
                        Text(verbatim: FilterRuleText.title(kind))
                            .font(.body.weight(.medium))
                            .foregroundStyle(GwydionColor.ink)
                        Text(verbatim: FilterRuleText.effect(rule, sourceTitle: { _ in nil }))
                            .font(.footnote)
                            .foregroundStyle(GwydionColor.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .accessibilityIdentifier("smart-rule-\(kind.rawValue)")
            if rule.isEnabled {
                ActionPicker(action: $rule.action)
                options
            }
        } header: {
            if isFirst { Text("Smart rules", bundle: .module) }
        }
    }

    @ViewBuilder
    private var options: some View {
        switch rule.condition {
        case let .duplicates(matchTitles):
            Toggle(LocalizedStringResource("Also match titles", bundle: .module), isOn: Binding(
                get: { matchTitles },
                set: { rule.condition = .duplicates(matchTitles: $0) }
            ))
        case let .shortPosts(minimum, exemptMedia):
            Stepper(value: Binding(
                get: { minimum },
                set: { rule.condition = .shortPosts(minimumCharacters: $0, exemptMedia: exemptMedia) }
            ), in: 10...500, step: 10) {
                Text("Fewer than \(minimum) characters", bundle: .module)
            }
            Toggle(LocalizedStringResource("Keep posts with media", bundle: .module), isOn: Binding(
                get: { exemptMedia },
                set: { rule.condition = .shortPosts(minimumCharacters: minimum, exemptMedia: $0) }
            ))
        case let .languages(allowed, filterUnknown):
            NavigationLink {
                LanguageAllowList(selection: Binding(
                    get: { allowed },
                    set: { rule.condition = .languages(allowed: $0, filterUnknown: filterUnknown) }
                ))
            } label: {
                LabeledContent {
                    if allowed.isEmpty {
                        Text("None chosen", bundle: .module)
                    } else {
                        Text(verbatim: allowed.map(FilterRuleText.languageName).formatted(.list(type: .and)))
                    }
                } label: {
                    Text("Languages I read", bundle: .module)
                }
            }
            Toggle(LocalizedStringResource("Also match posts with no stated language", bundle: .module), isOn: Binding(
                get: { filterUnknown },
                set: { rule.condition = .languages(allowed: allowed, filterUnknown: $0) }
            ))
        default:
            EmptyView()
        }
    }
}

/// Label / Collapse / Move to Filtered.
private struct ActionPicker: View {
    @Binding var action: FilterAction

    var body: some View {
        Picker(selection: $action) {
            // An imported rule may carry `.none`; show it as "Off" rather than an empty picker.
            ForEach(FilterRuleText.choosableActions + (action == .none ? [.none] : []), id: \.self) { action in
                Text(verbatim: FilterRuleText.actionName(action)).tag(action)
            }
        } label: {
            Text("Action", bundle: .module)
        }
        .pickerStyle(.menu)
    }
}

/// The allow-list of languages: checkmarks over a fixed list of common languages.
private struct LanguageAllowList: View {
    @Binding var selection: [String]

    var body: some View {
        Form {
            Section {
                ForEach(FilterRuleText.commonLanguages, id: \.self) { code in
                    let isOn = selection.contains(code)
                    Button {
                        if isOn { selection.removeAll { $0 == code } } else { selection.append(code) }
                    } label: {
                        HStack {
                            Text(verbatim: FilterRuleText.languageName(code)).foregroundStyle(GwydionColor.ink)
                            Spacer()
                            if isOn { Image(systemName: "checkmark").foregroundStyle(GwydionColor.accent) }
                        }
                        .frame(minHeight: GwydionSpacing.touchTarget)
                        .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            } footer: {
                Text("Posts in other languages are matched. Languages are compared by their main code, so English includes British and American English.", bundle: .module)
            }
            .glassRows()
        }
        .gwydionBackdrop()
        .navigationTitle(Text("Languages I read", bundle: .module))
    }
}

/// Add or edit a keyword rule. Changes are kept only with Save.
private struct KeywordRuleEditor: View {
    let ruleID: String
    let isNew: Bool
    let save: (SmartFilterRule) -> Void
    let delete: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var keywordsText: String
    /// The rule's keywords and the text they were shown as: an unchanged field saves them exactly, so a keyword
    /// with an embedded line break (possible in an imported rule set) is never split.
    private let originalKeywords: [String]
    private let originalKeywordsText: String
    @State private var scope: KeywordScope
    @State private var match: KeywordMatch
    @State private var ignoresDiacritics: Bool
    @State private var action: FilterAction
    @State private var isEnabled: Bool

    init(rule: SmartFilterRule?, save: @escaping (SmartFilterRule) -> Void, delete: (() -> Void)? = nil) {
        let keyword: KeywordCondition
        if let rule, case let .keywords(existing) = rule.condition {
            keyword = existing
        } else {
            keyword = KeywordCondition(keywords: [])
        }
        ruleID = rule?.id ?? SmartFilterRule.makeID()
        isNew = rule == nil
        self.save = save
        self.delete = delete
        // One keyword per line: commas stay part of a keyword (migrated keywords such as "red, blue" are
        // kept whole when a rule is opened and saved unchanged).
        originalKeywords = keyword.keywords
        originalKeywordsText = keyword.keywords.joined(separator: "\n")
        _keywordsText = State(initialValue: originalKeywordsText)
        _scope = State(initialValue: keyword.scope)
        _match = State(initialValue: keyword.match)
        _ignoresDiacritics = State(initialValue: keyword.ignoresDiacritics)
        _action = State(initialValue: rule?.action == FilterAction.none ? .moveToFiltered : rule?.action ?? .moveToFiltered)
        _isEnabled = State(initialValue: rule?.isEnabled ?? true)
    }

    private var keywords: [String] {
        if keywordsText == originalKeywordsText { return originalKeywords }
        var seen = Set<String>()
        return keywordsText
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    private var draft: SmartFilterRule {
        SmartFilterRule(
            id: ruleID,
            isEnabled: isEnabled,
            action: action,
            condition: .keywords(KeywordCondition(keywords: keywords, scope: scope, match: match, ignoresDiacritics: ignoresDiacritics))
        )
    }

    var body: some View {
        Form {
            Group {
                Section {
                    TextField(LocalizedStringResource("Keywords, one per line", bundle: .module), text: $keywordsText, axis: .vertical)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .accessibilityIdentifier("keyword-field")
                } header: {
                    Text("Keywords", bundle: .module)
                }
                Section {
                    Picker(selection: $scope) {
                        ForEach(KeywordScope.allCases, id: \.self) { Text(verbatim: FilterRuleText.scopeName($0)).tag($0) }
                    } label: {
                        Text("Look in", bundle: .module)
                    }
                    Picker(selection: $match) {
                        ForEach(KeywordMatch.allCases, id: \.self) { Text(verbatim: FilterRuleText.matchName($0)).tag($0) }
                    } label: {
                        Text("Match", bundle: .module)
                    }
                    Toggle(LocalizedStringResource("Ignore accents", bundle: .module), isOn: $ignoresDiacritics)
                } footer: {
                    Text("Ignoring accents makes “cafe” match “café”, and also “får” match “far”. Æ and ø are never changed.", bundle: .module)
                }
                Section {
                    ActionPicker(action: $action)
                    Toggle(LocalizedStringResource("Rule is on", bundle: .module), isOn: $isEnabled)
                } footer: {
                    if !keywords.isEmpty {
                        Text(verbatim: FilterRuleText.effect(draft, sourceTitle: { _ in nil }))
                    }
                }
                if let delete {
                    Section {
                        Button(role: .destructive) {
                            delete()
                            dismiss()
                        } label: {
                            Text("Delete rule", bundle: .module).frame(minHeight: GwydionSpacing.touchTarget)
                        }
                    }
                }
            }
            .glassRows()
        }
        .gwydionBackdrop()
        .navigationTitle(isNew ? Text("New keyword rule", bundle: .module) : Text("Keyword rule", bundle: .module))
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(LocalizedStringResource("Save", bundle: .module)) {
                    save(draft)
                    dismiss()
                }
                .disabled(keywords.isEmpty)
            }
        }
    }
}
