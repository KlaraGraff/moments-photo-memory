import Foundation

/// Whose library this is. The iPhone's library is a copy that iCloud can
/// always fill again, so when someone else signs in to iCloud on the phone,
/// the last account's library is moved aside (never deleted) and a new one
/// starts for the account now signed in. Accounts are opaque marks (a hash
/// of the iCloud user), never names or addresses.
public enum LibraryOwnership {
    public enum Decision: Equatable, Sendable {
        /// Open the library as it is.
        case keep
        /// Open it and mark it as this account's: a new library, or one
        /// from before libraries were marked.
        case adopt(String)
        /// Another account's library: move it aside, then start a new one
        /// marked as this account's.
        case moveAside(newOwner: String)
    }

    /// `owner`: the mark the library carries, if any. `account`: the
    /// account signed in now, or the last one seen when iCloud has not
    /// answered yet; nil when this device has never seen one.
    public static func decide(owner: String?, account: String?) -> Decision {
        guard let account, !account.isEmpty else { return .keep }
        guard let owner, !owner.isEmpty else { return .adopt(account) }
        return owner == account ? .keep : .moveAside(newOwner: account)
    }

    /// Whether the library may sync with the account iCloud says is signed
    /// in: only when it is that account's library. The owner is decided
    /// before iCloud may have answered (from the last account seen), so a
    /// late answer naming someone else keeps syncing off until the next
    /// launch moves the library aside; one account's changes never land in
    /// another's library or iCloud.
    public static func maySync(owner: String?, account: String) -> Bool {
        !account.isEmpty && owner == account
    }
}
