# Friday

A voice assistant for your Mac. Say "Okay Friday" or hold a key, and a calm British butler answers, or gets on with it. Claude does the thinking. Hearing you and speaking back both happen on your Mac.

## Install

You need a Mac with an Apple chip, macOS 26 or later, and a paid Claude plan.

1. [Download Friday](https://github.com/blitzzcreate/customskydive/releases/download/preview/Friday.dmg) and open the file.
2. Drag Friday into Applications.
3. Open Friday from Applications. macOS will say it can't verify it, because this test version isn't registered with Apple. Click **Done**.
4. Go to System Settings > Privacy & Security, scroll down, and click **Open Anyway** next to Friday.

Friday walks you through the rest. It thinks with Claude Code, so it offers to install that and sign you in. Then macOS asks for two permissions:

- **Microphone**, so Friday can hear you.
- **Accessibility**, so it can control apps and holding Right Option works everywhere.

Others come up the first time they're needed, such as Calendar, Contacts, controlling Music, or Screen Recording for looking at pictures of your screen. Screen Recording only starts working after you quit and reopen Friday.

The first launch downloads the voice, so give it a few minutes. To update, download Friday again and replace the old one.

After an update, macOS treats Friday as a new app, so it asks for permission to control apps again. Friday shows a **Set Up Permission** button that clears the old switch and takes you to the right page. The list is called Accessibility, Device Control and Data Access, or System & App Protection Override, depending on your version of macOS.

## Using it

| Do this | What happens |
|---|---|
| Say "Okay Friday" or "Hey Friday", with your request in the same breath if you like | Friday answers or does it |
| Hold Right Option, talk, let go | The same, without the wake phrase |
| Keep talking after an answer | Friday is still listening, for up to a minute of quiet |
| Say "Okay Friday, that's good" | Stops it. Over laptop speakers this can take a second try |
| Press Escape or click the orb | Always stops it |
| Say "Good night, Friday" | Recaps the day, previews tomorrow and winds down |

Things to try:

- "Open Notes and write a shopping list."
- "What's on my calendar tomorrow?"
- "Set a timer for 25 minutes." or "Start focus mode for an hour."
- "When I say homework mode, open Notes and Chrome."
- "Show me how to add a filter in Numbers." Friday circles where to click and waits for you. Tap Right Command to skip ahead.
- "Remember that I prefer window seats."

The menu bar icon, or a right-click on the orb, has typing, voices, muting, the wake phrase, learning your voice, Open at Login, and Friday's Files, where you can read and edit everything it remembers.

Orb colors: blue is listening, purple is thinking, gold is talking, red is waiting for your permission, and orange means something went wrong.

### Email, calendars and music

Friday uses the connectors in your Claude account, such as Gmail, Google Calendar, Microsoft 365 and Spotify. Add them at [claude.ai](https://claude.ai/customize/connectors). Without them, it uses the Mail, Calendar, Reminders, Messages, Notes, Music and Spotify apps on your Mac.

### Do Not Disturb

macOS doesn't let apps switch this on, so focus mode uses two shortcuts you make once in the Shortcuts app: "Friday Focus On" and "Friday Focus Off". Ask Friday how, and it will walk you through it.

## What Friday asks about first

The app checks every action itself, so Claude can't skip this, whatever a web page or email says.

- **A spoken yes or a click:** sending emails and messages, overwriting files, changing many files at once.
- **Touch ID:** moving files to the Trash, deleting events, buying things, passwords.
- **Never:** deleting files for good, emptying the Trash, typing into Terminal, changing Privacy & Security settings.

It judges buttons by their labels, so a misleading page could still fool it. Keep an eye on it around money.

## Privacy

- To hear "Okay Friday", the microphone stays on, and macOS shows its orange dot. That audio is checked on your Mac and thrown away. You can turn this off in the menu.
- What you ask goes to Claude as text. So does whatever Friday reads to do the job: your screen, an email, a file.
- Friday uses your Claude Code sign-in and never sees it. It ignores API keys, so it can't run up a separate bill.
- Memories, saved commands and a few days of what you asked for are kept in plain files on your Mac. Your voiceprint stays there too.
- "Only Answer to My Voice" is a filter, not a lock. A similar voice or a recording can get through.

Running it on your own Claude plan is meant for personal use. If you share the app with other people, switch it to the Claude API.

## Working on it

`Sources/FridayCore` holds the logic, and runs anywhere Swift does. `Sources/Friday` is the Mac app.

```bash
swift test
```

To build and install your own changes, you need Xcode 26 or later:

```bash
./scripts/build-app.sh --install
```

If you have a free Apple Development certificate in Xcode, macOS keeps Friday's permissions between builds.

To check the voice, speech recognition and orb without talking:

```bash
build/Friday.app/Contents/MacOS/Friday --self-test /tmp
```

## Credits

[FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0) runs the voices: [Paradee](https://huggingface.co/sahilmahendrakar/Paradee-8M-v1.3) and [Kokoro](https://huggingface.co/hexgrad/Kokoro-82M), both Apache 2.0.
