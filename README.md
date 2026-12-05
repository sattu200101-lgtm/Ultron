# ULTRON // Voice-First Neural AI Assistant

Voice-first futuristic AI assistant and chatbot powered by **Gemini** (Brain + Function Calling + Neural TTS) and **ElevenLabs** (Voice), built with a zero-dependency PowerShell HTTP backend and a reactive orange/blue HUD.

## Features
- **Voice-First Reactor Core**: Interactive canvas orb with real-time mic energy meter, Push-to-Talk, and Hands-Free Wake Word (`"Hey Ultron"`).
- **Voice Synthesis**: ElevenLabs TTS (`eleven_flash_v2_5`) with automatic fallback to Gemini Neural TTS (`gemini-3.8-flash-tts`) and Browser SpeechSynthesis.
- **Chatbot + Tool Calling**: Answers general questions and invokes tools autonomously:
  - **YouTube**: Live video search and embedded HUD player.
  - **Calendar**: Persistent event scheduling, Google Calendar deep-links, and `.ics` export.
  - **Google Meet**: Instant Meet room creation and meeting history.
  - **Calls & Contacts**: Contact directory, `tel:` / Meet video call launcher, active call timer HUD, and call log.
  - **Persistent Memory**: Long-term facts, preferences, people, and notes stored in `data/memory.json` and injected into every turn.

## Launch
```powershell
powershell -ExecutionPolicy Bypass -File .\server.ps1
```
Then open `http://localhost:8000/`.