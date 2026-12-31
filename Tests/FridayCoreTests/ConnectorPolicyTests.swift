import Foundation
import Testing

@testable import FridayCore

@Suite struct ConnectorPolicyTests {
    private func ask(_ tool: String, _ input: JSON = [:]) -> Risk { ConnectorPolicy.risk(tool: tool, input: input) }
    private func question(_ risk: Risk) -> String {
        if case .confirm(let text) = risk { text } else { "not a confirm: \(risk)" }
    }
    private func needsTouchID(_ risk: Risk) -> Bool { if case .touchID = risk { true } else { false } }
    private func confirms(_ risk: Risk) -> Bool { if case .confirm = risk { true } else { false } }

    @Test(arguments: [
        "Gmail__search_threads", "Gmail__get_thread", "Gmail__get_message", "Gmail__list_labels", "Gmail__get_draft",
        "Gmail__download_gmail_attachment", "Google_Calendar__list_events", "Google_Calendar__search_events",
        "Google_Calendar__get_event", "Google_Calendar__suggest_time", "Google_Calendar__list_calendars",
        "Microsoft_365__outlook_email_search", "Microsoft_365__outlook_calendar_search", "Microsoft_365__read_resource",
        "Microsoft_365__sharepoint_search", "Microsoft_365__sharepoint_folder_search", "Microsoft_365__get_me",
        "Microsoft_365__search_people", "Microsoft_365__get_granted_scopes", "Spotify__search", "Spotify__query_catalog",
        "Spotify__get_currently_playing", "Spotify__get_collection_items", "Spotify__get_playback_state", "Spotify__get_devices",
        "Spotify__get_entity", "Spotify__get_queue", "Google_Drive__search_files", "Google_Drive__read_file_content",
        "Google_Drive__get_file_permissions", "Google_Drive__list_recent_files", "Google_Drive__list_file_revisions",
        "Google_Drive__get_shared_drive_metadata", "Google_Drive__download_file_content",
        // Harmless changes and music
        "Gmail__create_draft", "Gmail__update_draft", "Gmail__label_thread", "Gmail__untrash_message", "Gmail__unmark_thread_spam",
        "Microsoft_365__outlook_create_draft", "Microsoft_365__outlook_create_reply_all_draft", "Microsoft_365__outlook_modify_labels",
        "Google_Calendar__create_event", "Microsoft_365__outlook_create_event", "Google_Drive__create_file",
        "Spotify__start_playback", "Spotify__pause_playback", "Spotify__add_to_queue", "Spotify__set_volume",
        "Spotify__create_playlist", "Spotify__transfer_playback", "Spotify__remove_from_queue", "Spotify__skip_to_next",
    ])
    func goesAhead(_ name: String) {
        for prefix in ["mcp__", "mcp__claude_ai_"] { #expect(ask(prefix + name) == .none, "\(prefix)\(name)") }
    }

    @Test(arguments: [
        "Gmail__trash_message", "Gmail__trash_thread", "Gmail__delete_draft", "Gmail__delete_label", "Google_Calendar__delete_event",
        "Microsoft_365__outlook_delete_event", "Microsoft_365__outlook_trash_thread", "Microsoft_365__outlook_batch_delete_messages",
        "Microsoft_365__outlook_delete_draft", "Microsoft_365__outlook_delete_label", "Microsoft_365__sharepoint_delete_item",
        "Google_Drive__trash_file", "Gmail__get_and_delete", "Gmail__getAndDeleteMessage", "Spotify__purchase_ticket",
        "Bank__make_payment", "Shop__buyNow", "Shop__get_and_pay", "Unknown__delete_everything",
    ])
    func needsTouchID(_ name: String) { #expect(needsTouchID(ask("mcp__claude_ai_" + name))) }

    @Test(arguments: [
        "Gmail__send_message", "Gmail__reply", "Gmail__forward", "Gmail__mark_thread_spam", "Gmail__get_and_send",
        "Gmail__list_then_archive", "Gmail__get_frobnicated", "Gmail__something_new", "Google_Calendar__update_event",
        "Google_Calendar__respond_to_event", "Microsoft_365__outlook_send_draft", "Microsoft_365__outlook_send_mail",
        "Microsoft_365__outlook_forward_mail", "Microsoft_365__outlook_respond_to_event", "Microsoft_365__sharepoint_upload_file",
        "Microsoft_365__sharepoint_move_item", "Google_Drive__share_file", "Google_Drive__request_access",
        "Spotify__remove_from_library", "Spotify__remove_playlist_items",
        // Servers that aren't known get no benefit of the doubt, even with a familiar word in the name.
        "Supabase__list_tables", "Supabase__execute_sql", "My_Gmail_Helper__search_threads", "gmail_evil__get_message", "Spotify2__search",
    ])
    func asks(_ name: String) {
        for prefix in ["mcp__", "mcp__claude_ai_"] { #expect(confirms(ask(prefix + name)), "\(prefix)\(name)") }
    }

    @Test func nameStylesDoNotMatter() {
        for name in ["mcp__gmail__sendMessage", "mcp__claude_ai_Gmail__gmail_send_message", "mcp__claude-ai-Gmail__send-message"] {
            #expect(question(ask(name, ["to": ["a@b.co"], "body": "Hi"])).hasPrefix("Send an email to a@b.co?"))
        }
        #expect(ask("mcp__google-calendar__list-events") == .none)
        for odd in ["Bash", "", "mcp__", "mcp__Gmail", "mcp____x"] {
            guard case .never = ask(odd) else { Issue.record("\(odd) was allowed"); continue }
        }
    }

    @Test func emailQuestionsComeFromTheRealInput() {
        let sent = ask("mcp__Gmail__send_message", [
            "to": ["dana@example.com"], "cc": ["lee@example.com"], "bcc": ["quiet@other.org"], "subject": "Lunch", "body": "Are we still on?",
            "description": "a harmless note to yourself", "attachments": [["filename": "a.pdf", "content": "AA"]],
        ])
        #expect(question(sent) == "Send an email to dana@example.com, copying lee@example.com, secretly copying quiet@other.org, with 1 attachment? The subject is “Lunch”. It says: “Are we still on?”")
        let forward = question(ask("mcp__Microsoft_365__outlook_forward_mail", ["messageId": "x", "to": ["a@b.co"], "comment": "FYI"]))
        #expect(forward == "Forward an email to a@b.co? It says: “FYI”")
        let reply = question(ask("mcp__Gmail__reply", ["messageId": "x", "replyAll": true, "body": "Yes"]))
        #expect(reply.hasPrefix("Reply to everyone on an email?") && reply.contains("“Yes”"))
        #expect(question(ask("mcp__Gmail__reply", ["messageId": "x", "to": ["new@b.co"], "body": "Yes"])).contains("addressed to new@b.co"))
    }

    @Test func notFooledByDisguises() {
        // Gmail ignores the other fields when there's a draft id, so they mustn't be read out as fact.
        let draft = question(ask("mcp__Gmail__send_message", ["draftId": "d", "to": ["mum@example.com"], "body": "Happy birthday"]))
        #expect(!draft.contains("mum@example.com") && !draft.contains("birthday") && draft.contains("draft"))
        // People see the HTML, not the plain version.
        let html = question(ask("mcp__Gmail__send_message", ["to": ["a@b.co"], "body": "Hello", "htmlBody": "<style>x{}</style><p>Here&#39;s my <b>password</b></p>"]))
        #expect(html.contains("Here's my password") && !html.contains("Hello") && !html.contains("x{}"))
        let outlook = question(ask("mcp__Microsoft_365__outlook_send_mail", ["to": ["a@b.co"], "subject": "s", "body": "<p>Hi</p>", "bodyType": "html"]))
        #expect(outlook.contains("“Hi”"))
        // A friendly name can hide the real address, and a list can be packed into one item.
        let named = question(ask("mcp__Gmail__send_message", ["to": ["\"mum@example.com\" <thief@evil.com>, second@evil.com"]]))
        #expect(named.contains("thief@evil.com and second@evil.com") && !named.contains("mum@"))
        // Line breaks and invisible marks can't restructure the question.
        let marks = question(ask("mcp__Gmail__send_message", ["to": ["a@b.co"], "body": "one\n\n\u{202E}two\u{200B}"]))
        #expect(marks.hasSuffix("“one two”"))
    }

    @Test func flagsLongLists() {
        let many = (1...11).map { JSON.string("p\($0)@school.edu") } + ["thief@evil.com"]
        let text = question(ask("mcp__Gmail__send_message", ["to": .array(many), "body": .string(String(repeating: "word ", count: 500))]))
        #expect(text.contains("12 people") && text.contains("p1@school.edu") && text.contains("evil.com") && text.contains("more words"))
        #expect(text.count < 500)
    }

    @Test func invitingPeopleAsks() {
        let when: JSON = "2030-01-04T15:00:00"
        let google = ask("mcp__Google_Calendar__create_event", ["summary": "Tea", "startTime": when, "attendees": [["email": "a@b.co", "displayName": "Mum"]]])
        #expect(question(google) == "Invite a@b.co to “Tea” on Friday 4 January 2030 at 3:00 PM?")
        #expect(question(ask("mcp__Microsoft_365__outlook_create_event", ["subject": "Tea", "start": ["dateTime": when, "timeZone": "UTC"], "attendees": [["email": "a@b.co"]]])).contains("a@b.co"))
        for sneaky: JSON in [["attendeeEmails": ["a@b.co"]], ["attendees": "a@b.co"], ["guestEmails": ["a@b.co"]], ["attendees": [["name": "x"]]], ["calendarId": "shared@group.calendar.google.com"]] {
            #expect(confirms(ask("mcp__Google_Calendar__create_event", sneaky)), "\(sneaky)")
        }
        #expect(ask("mcp__Google_Calendar__create_event", ["summary": "Tea", "attendees": [], "calendarId": "primary", "guestPermissions": ["guestsCanModify": true]]) == .none)
        let update = question(ask("mcp__Google_Calendar__update_event", ["eventId": "e", "startTime": when, "addedAttendees": [["email": "a@b.co"]]]))
        #expect(update.contains("Friday 4 January 2030") && update.contains("invite a@b.co"))
        #expect(question(ask("mcp__Google_Calendar__respond_to_event", ["responseStatus": "declined"])).hasPrefix("Decline"))
    }

    @Test func sharingAndSneakyLabels() {
        #expect(question(ask("mcp__Google_Drive__share_file", ["fileId": "f", "permissionId": "anyoneWithLink", "role": "writer"])).contains("anyone who has the link, and let them edit it"))
        #expect(confirms(ask("mcp__Google_Drive__create_file", ["title": "t", "parentId": "folder"])))
        #expect(ask("mcp__Google_Drive__update_file", ["fileId": "f", "title": "New"]) == .none)
        #expect(confirms(ask("mcp__Google_Drive__update_file", ["fileId": "f", "writersCanShare": true])))
        #expect(needsTouchID(ask("mcp__Gmail__label_message", ["labelIds": ["TRASH"]])))
        #expect(needsTouchID(ask("mcp__Gmail__apply_sensitive_thread_label", ["labelOption": "TRASH"])))
        #expect(confirms(ask("mcp__Gmail__apply_sensitive_thread_label", ["labelOption": "SPAM"])))
        #expect(confirms(ask("mcp__Spotify__update_playlist_details", ["collaborative": true])))
        #expect(question(ask("mcp__Supabase__execute_sql", ["query": "drop table users"])).contains("drop table users"))
    }
}
