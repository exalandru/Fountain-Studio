# Privacy

[Version française](PRIVACY.fr.md)

Fountain Studio is a free, open source app that runs on your Mac. We run no server. We collect nothing: no account with us, no
analytics, no telemetry, no crash reports, no update check. OpenAI and the other providers named below do not sponsor or
endorse the app.

## What leaves your Mac, and when

Text leaves only when you ask for something that needs a provider you chose: an assistant command, a connection test, a list
of models, or reading aloud with an online or server voice. Writing, opening, saving and exporting send nothing.

- Assistant commands send the provider of the AI settings what the command needs: the selected text and its scene, your
  question, the whole script for an analysis, passages of your project's scripts, and, for a project, parts of its bible,
  brief, accepted facts and idea cards. "What the assistant sees" shows the project part.
- Test connection sends a few words written by the app. Listing models and checking a key send your key or sign-in, not your
  script.
- Reading aloud sends the provider of the Speech settings the lines being read, up to three lines ahead, with the chosen voice,
  model, language and acting directions. Listing voices also asks that provider; listening to a voice
  sample sends it one line of the script. Stop or pause cancels what is in
  flight. Mac voices work on your Mac and send nothing.

## To whom

Only to the provider you chose, at its address: OpenAI, Anthropic, Google, Mistral, ElevenLabs, or the address you typed for
Ollama or your own server (an address starting with http:// is not encrypted). What a provider does with what it receives is
governed by its own terms and privacy policy.

"Get a key" and "Manage usage" open a web page in your browser.

## Continue with ChatGPT

This is optional. It lets the assistant use your ChatGPT plan instead of an API key. It does not give the app your ChatGPT
conversations, and the app never asks for your password or cookies.

- You sign in on OpenAI's own page in your browser. The app sends OpenAI its name and a random identifier of this
  installation, and waits for the answer on your Mac only (127.0.0.1), for five minutes at most.
- The app receives your account identifier and email address, and tokens that let it send your requests. It then asks OpenAI
  which models your account has.
- Requests on the plan go to OpenAI's API with the instruction not to store the response. OpenAI's terms and privacy policy
  apply to them.
- A token is renewed only when a request of yours needs it. Speech never uses it.
- Sign out stops the requests, asks OpenAI to revoke the sign-in and removes the tokens from this Mac, even when OpenAI cannot
  be reached; the app then tells you. If the Keychain refuses to remove them, they stay on this Mac and the app says so. You can
  also disconnect the app in ChatGPT's settings.

## What is kept on your Mac, and how to delete it

- API keys: in the macOS Keychain. Remove them in the AI settings. If the Keychain refuses a key, it is kept in memory until
  you quit. After an update from an earlier version, the Keychain item that version made is kept on purpose, so that it still
  works: it still holds your key, and removing the key in the AI settings does not remove it (delete it by hand, see below).
- ChatGPT sign-in: tokens in one Keychain item, removed by Sign out. After signing out, a second item keeps the identifier of
  this installation, the client identifier OpenAI issued to you, your account identifier and your email address, so that the
  next sign-in reuses them.
- To remove every item by hand: open Keychain Access and delete the items named io.fountainstudio.assistant.
- Settings (providers, addresses, models, choices; no key and no token): in the app's preferences,
  ~/Library/Preferences/com.exalandru.fountainstudio.plist.
- Kept audio: lines already read, in ~/Library/Caches/com.exalandru.fountainstudio/ReadAloud (500 MB at most). Clear it in the
  AI settings.
- Your scripts, and what the assistant found in them (findings, facts, ideas): in your own files and in the folders beside them.
  Delete them like any file.
