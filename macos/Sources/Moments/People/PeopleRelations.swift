import Foundation
import MomentsCore
import SwiftData
import SwiftUI

/// Everyone's relation on this Mac ("me", the sweetheart, mother, a
/// friend…), kept with the library's other People choices: in the store, by
/// opaque person ID, never synced. A relation is relative (her younger
/// brother is not his), so each Mac has its own, like the names.
enum PeopleRelationStore {
    /// Person ID → `PersonRelation.storedValue`.
    static let key = "moments.people.relations"
    /// Set once the people named before relations existed were read for
    /// names that already say what they are ("我", "妈妈").
    static let inferredKey = "moments.people.relationsInferred"

    static func relations(_ defaults: any DecisionStore = LibraryDecisions.shared) -> PersonRelations {
        PersonRelations(stored: (defaults.dictionary(forKey: key) as? [String: String]) ?? [:])
    }

    static func save(_ relations: PersonRelations, defaults: any DecisionStore = LibraryDecisions.shared) {
        let stored: [String: String] = relations.stored
        if stored.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(stored, forKey: key) }
    }

    /// Sets (or with nil clears) one person's relation. Giving someone "me"
    /// or the sweetheart takes it from whoever had it.
    static func set(_ relation: PersonRelation?, for personID: String, defaults: any DecisionStore = LibraryDecisions.shared) {
        save(relations(defaults).setting(relation, for: personID), defaults: defaults)
    }

    /// A person just got this name: when it is a relation word ("我",
    /// "妈妈") and they have no relation yet, it becomes theirs. Returns
    /// whether anything changed.
    @discardableResult
    static func noteNamed(personID: String, name: String?, defaults: any DecisionStore = LibraryDecisions.shared) -> Bool {
        let before: PersonRelations = relations(defaults)
        let after: PersonRelations = before.inferringIfUnset(personID: personID, name: name)
        guard after != before else { return false }
        save(after, defaults: defaults)
        return true
    }

    /// Two people became one (see `PeopleStoreActions.merge`).
    static func merge(sourceID: String, into targetID: String, defaults: any DecisionStore = LibraryDecisions.shared) {
        let before: PersonRelations = relations(defaults)
        let after: PersonRelations = before.merging(sourceID: sourceID, into: targetID)
        if after != before { save(after, defaults: defaults) }
    }

    /// Brings the relations in step with the people: drops those of people
    /// who are gone and, once per library, gives the people named before
    /// relations existed the relation their name says. Returns whether
    /// anything changed.
    @discardableResult
    static func reconcile(people: [Person], defaults: any DecisionStore = LibraryDecisions.shared) -> Bool {
        // Nothing to go by yet (a library still opening, or with nobody in
        // it): leave everything as it is.
        guard !people.isEmpty else { return false }
        let before: PersonRelations = relations(defaults)
        var after: PersonRelations = before.keeping(only: Set(people.map { (person: Person) -> String in person.id }))
        if !defaults.bool(forKey: inferredKey) {
            let named: [Person] = people
                .filter { (person: Person) -> Bool in !person.hidden }
                .sorted { (left: Person, right: Person) -> Bool in (left.createdAt, left.id) < (right.createdAt, right.id) }
            for person in named {
                after = after.inferringIfUnset(personID: person.id, name: person.name)
            }
            defaults.set(true, forKey: inferredKey)
        }
        guard after != before else { return false }
        save(after, defaults: defaults)
        return true
    }

    // MARK: Labels

    /// The relation as the app shows it: a built-in choice in the Mac's
    /// language, typed words as typed.
    static func label(_ relation: PersonRelation) -> String {
        switch relation {
        case .kind(let kind): return label(kind)
        case .custom(let text): return text
        }
    }

    static func label(_ kind: PersonRelation.Kind) -> String {
        switch kind {
        case .me: return String(localized: "Me")
        case .partner: return String(localized: "Sweetheart")
        case .father: return String(localized: "Dad")
        case .mother: return String(localized: "Mom")
        case .olderBrother: return String(localized: "Older brother")
        case .olderSister: return String(localized: "Older sister")
        case .youngerBrother: return String(localized: "Younger brother")
        case .youngerSister: return String(localized: "Younger sister")
        case .friend: return String(localized: "Friend")
        case .bestFriend: return String(localized: "Best friend")
        case .classmate: return String(localized: "Classmate")
        case .colleague: return String(localized: "Colleague")
        }
    }

    // MARK: Search

    /// What finds each visible, named person's photos in a search: their
    /// name, then the words of their relation ("闺蜜" finds the best friend,
    /// "家人" the family).
    static func searchWords(people: [Person], relations: PersonRelations) -> [String: [String]] {
        var words: [String: [String]] = [:]
        for person in people where !person.hidden {
            let name: String = person.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !name.isEmpty else { continue }
            var found: [String] = [name]
            if let relation = relations.relation(of: person.id) {
                found += relation.searchWords
                // The label in the Mac's language, in case it is none of the above.
                found.append(label(relation))
            }
            words[person.id] = found
        }
        return words
    }

    /// Changes whenever a search would read the people differently.
    static func searchKey(people: [Person], relations: PersonRelations) -> Int {
        var hasher = Hasher()
        for person in people {
            hasher.combine(person.id)
            hasher.combine(person.name)
            hasher.combine(person.hidden)
        }
        for (personID, value) in relations.stored.sorted(by: { (left: (key: String, value: String), right: (key: String, value: String)) -> Bool in left.key < right.key }) {
            hasher.combine(personID)
            hasher.combine(value)
        }
        return hasher.finalize()
    }
}

/// The name shown next to what each of you writes (`AuthorNames`) follows
/// the person marked "me" or the sweetheart in the photos: while someone is
/// marked, the author name is theirs and changes with it; a name typed
/// before (the old Settings field, or a memory book's) is kept aside and
/// comes back when nobody is marked.
enum AuthorNamesFollowPeople {
    static let savedMyNameKey = "moments.people.myName.beforeMarked"
    static let savedPartnerNameKey = "moments.people.partnerName.beforeMarked"

    static func apply(people: [Person], relations: PersonRelations, defaults: UserDefaults = .standard) {
        let shown = { (role: PersonRelation.Role) -> String? in
            guard let personID = relations.personID(for: role),
                  let person = people.first(where: { (person: Person) -> Bool in person.id == personID }),
                  !person.hidden
            else { return nil }
            return person.name
        }
        mirror(valueKey: AuthorNames.myNameKey, savedKey: savedMyNameKey, taggedName: shown(.me), defaults: defaults)
        mirror(valueKey: AuthorNames.partnerNameKey, savedKey: savedPartnerNameKey, taggedName: shown(.partner), defaults: defaults)
    }

    private static func mirror(valueKey: String, savedKey: String, taggedName: String?, defaults: UserDefaults) {
        let before = AuthorNameMirror.State(value: defaults.string(forKey: valueKey), saved: defaults.string(forKey: savedKey))
        let after: AuthorNameMirror.State = AuthorNameMirror.next(before, taggedName: taggedName)
        guard after != before else { return }
        if after.saved != before.saved {
            if let saved = after.saved { defaults.set(saved, forKey: savedKey) } else { defaults.removeObject(forKey: savedKey) }
        }
        if after.value != before.value {
            if let value = after.value { defaults.set(value, forKey: valueKey) } else { defaults.removeObject(forKey: valueKey) }
        }
    }
}

/// Keeps what depends on who is "me" and the sweetheart in step with the
/// people, whichever screen is showing: the relations of people who are
/// gone, the one-time reading of names that already say a relation, and the
/// names next to what each of you writes. It draws nothing.
struct PeopleIdentityDriver: View {
    let store: LibraryStore
    @Query private var people: [Person]

    private var key: Int {
        var hasher = Hasher()
        hasher.combine(store.relationRevision)
        for person in people {
            hasher.combine(person.id)
            hasher.combine(person.name)
            hasher.combine(person.hidden)
        }
        return hasher.finalize()
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .task(id: key) {
                if PeopleRelationStore.reconcile(people: people) { store.relationsChanged() }
                AuthorNamesFollowPeople.apply(people: people, relations: PeopleRelationStore.relations())
            }
    }
}

/// The small "relationship" control beside a person's name: "Me", the
/// sweetheart, family, friends, or the person's own words. "Me" and the
/// sweetheart say who has them now, since choosing one takes it from them.
struct PersonRelationMenu: View {
    /// The relation shown; nil reads "Relationship", faintly.
    let relation: PersonRelation?
    /// The names of whoever else is "me" and the sweetheart now.
    let meHolder: String?
    let partnerHolder: String?
    let onPick: (PersonRelation?) -> Void

    @State private var isTyping = false
    @State private var typed = ""

    var body: some View {
        Menu {
            choice(.kind(.me), holder: meHolder)
            choice(.kind(.partner), holder: partnerHolder)
            Divider()
            ForEach(PersonRelation.Kind.family, id: \.self) { (kind: PersonRelation.Kind) in
                choice(.kind(kind), holder: nil)
            }
            Divider()
            ForEach(PersonRelation.Kind.others, id: \.self) { (kind: PersonRelation.Kind) in
                choice(.kind(kind), holder: nil)
            }
            Divider()
            if let typedRelation {
                choice(typedRelation, holder: nil)
            }
            Button(String(localized: "Write your own…")) {
                if case .custom(let text)? = relation { typed = text } else { typed = "" }
                isTyping = true
            }
            if relation != nil {
                Button(String(localized: "No relationship")) { onPick(nil) }
            }
        } label: {
            chip
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "Relationship"))
        .accessibilityLabel(String(localized: "Relationship"))
        .accessibilityValue(shownLabel ?? "")
        .alert(String(localized: "Relationship"), isPresented: $isTyping) {
            TextField(String(localized: "For example, roommate"), text: $typed)
            Button(String(localized: "Save")) {
                if let picked = PersonRelation(typed: typed) { onPick(picked) }
            }
            .keyboardShortcut(.defaultAction)
            Button(String(localized: "Cancel"), role: .cancel) {}
        }
    }

    /// The relation as words, when there is one.
    private var shownLabel: String? {
        guard let relation else { return nil }
        return PeopleRelationStore.label(relation)
    }

    /// The person's own words, listed checked above "Write your own…".
    private var typedRelation: PersonRelation? {
        guard case .custom? = relation else { return nil }
        return relation
    }

    private var chip: some View {
        HStack(spacing: 3) {
            Text(shownLabel ?? String(localized: "Relationship"))
                .foregroundStyle(relation == nil ? Paper.muted : Paper.ink)
                .lineLimit(1)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Paper.muted)
        }
        .font(.caption)
        .padding(.horizontal, 9)
        .padding(.vertical, 3)
        .background(Capsule().fill(Paper.well))
        .contentShape(Capsule())
    }

    /// One choice, checked when it is the person's; "me" and the sweetheart
    /// name whoever else has them.
    private func choice(_ value: PersonRelation, holder: String?) -> some View {
        let label: String = PeopleRelationStore.label(value)
        let title: String = holder.map { (name: String) -> String in String(localized: "\(label) (now \(name))") } ?? label
        return Toggle(title, isOn: Binding(
            get: { relation == value },
            set: { (isOn: Bool) in onPick(isOn ? value : nil) }
        ))
    }
}
