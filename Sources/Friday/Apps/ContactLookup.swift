import Contacts
import FridayCore

/// Finds people in the Mac's Contacts.
final class ContactLookup: @unchecked Sendable {
    private let store = CNContactStore()

    func find(_ query: String) async throws -> [AppsContact] {
        // A refusal is thrown as an error, so both ways of saying no end up here.
        guard (try? await store.requestAccess(for: .contacts)) == true else {
            throw AppsError("I'm not allowed to see your contacts. Turn on Friday in System Settings, Privacy & Security, Contacts.")
        }
        let keys = [
            CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey,
            CNContactPhoneNumbersKey, CNContactEmailAddressesKey,
        ].map { $0 as CNKeyDescriptor }
        var found: [AppsContact] = []
        try store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { contact, stop in
            if Task.isCancelled { stop.pointee = true }
            let person = Self.read(contact)
            if AppsMessages.matches(person, query) { found.append(person) }
        }
        try Task.checkCancellation()
        return found
    }

    private static func read(_ contact: CNContact) -> AppsContact {
        let name = [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " ")
        return AppsContact(
            name: name.isEmpty ? contact.organizationName : name, nickname: contact.nickname,
            phones: contact.phoneNumbers.map { .init(label: label($0.label), value: $0.value.stringValue) },
            emails: contact.emailAddresses.map { .init(label: label($0.label), value: $0.value as String) })
    }

    private static func label(_ label: String?) -> String {
        label.map { CNLabeledValue<NSString>.localizedString(forLabel: $0) } ?? ""
    }
}
