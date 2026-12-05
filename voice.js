(function () {
  const SpeechRec = window.SpeechRecognition || window.webkitSpeechRecognition;

  let recognition = null;
  let isListening = false;
  let handsFree = false;
  let muted = false;
  let currentAudio = null;
  let audioCtx = null;
  let micStream = null;
  let micRaf = null;
  let speakRaf = null;
  let onCommandCb = null;
  let awaitFollowUp = false;

  function setTranscript(txt) {
    const el = document.getElementById("live-transcript");
    if (el) el.textContent = txt;
  }

  function updateVoiceEngineBadge(label, warning) {
    const pill = document.getElementById("voice-engine-text");
    const wrap = document.getElementById("voice-engine-pill");
    if (pill) pill.textContent = "VOICE: " + label;
    if (wrap && warning) wrap.title = warning;
  }

  async function startMicMeter() {
    try {
      if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) return;
      if (!audioCtx) audioCtx = new (window.AudioContext || window.webkitAudioContext)();
      micStream = await navigator.mediaDevices.getUserMedia({ audio: true });
      const src = audioCtx.createMediaStreamSource(micStream);
      const analyser = audioCtx.createAnalyser();
      analyser.fftSize = 64;
      src.connect(analyser);
      const data = new Uint8Array(analyser.frequencyBinCount);

      const tick = () => {
        if (!isListening) return;
        analyser.getByteFrequencyData(data);
        let sum = 0;
        for (let i = 0; i < data.length; i++) sum += data[i];
        const avg = sum / data.length / 160;
        window.UltronOrb && window.UltronOrb.setEnergy(Math.max(0.12, avg));
        micRaf = requestAnimationFrame(tick);
      };
      tick();
    } catch (_) {}
  }

  function stopMicMeter() {
    if (micRaf) cancelAnimationFrame(micRaf);
    micRaf = null;
    if (micStream) {
      micStream.getTracks().forEach((tr) => tr.stop());
      micStream = null;
    }
  }

  function stopSpeaking() {
    if (speakRaf) cancelAnimationFrame(speakRaf);
    speakRaf = null;
    if (currentAudio) {
      try {
        currentAudio.pause();
        currentAudio.src = "";
      } catch (_) {}
      currentAudio = null;
    }
    if (window.speechSynthesis) {
      window.speechSynthesis.cancel();
    }
    const stopBtn = document.getElementById("btn-stop-speak");
    if (stopBtn) stopBtn.disabled = true;
    window.UltronOrb && window.UltronOrb.setState(isListening ? "listening" : "standby");
  }

  function cleanTextForSpeech(text) {
    return (text || "")
      .replace(/```[\s\S]*?```/g, " Code block omitted. ")
      .replace(/`([^`]+)`/g, "$1")
      .replace(/\*\*([^*]+)\*\*/g, "$1")
      .replace(/\*([^*]+)\*/g, "$1")
      .replace(/#+\s*/g, "")
      .replace(/https?:\/\/\S+/g, "")
      .replace(/\s+/g, " ")
      .trim();
  }

  function speakWebSpeech(text) {
    return new Promise((resolve) => {
      if (!window.speechSynthesis) { resolve(); return; }
      const utt = new SpeechSynthesisUtterance(text);
      const voices = window.speechSynthesis.getVoices();
      const preferred = voices.find((v) => /David|Guy|Daniel|Google UK English Male|Microsoft Mark/i.test(v.name)) || voices[0];
      if (preferred) utt.voice = preferred;
      utt.rate = 1.02;
      utt.pitch = 0.88;
      updateVoiceEngineBadge("BROWSER TTS");
      const stopBtn = document.getElementById("btn-stop-speak");
      if (stopBtn) stopBtn.disabled = false;
      window.UltronOrb && window.UltronOrb.setState("speaking");

      let pulseT = 0;
      const anim = () => {
        if (!window.speechSynthesis.speaking) return;
        pulseT += 0.25;
        window.UltronOrb && window.UltronOrb.setEnergy(0.35 + 0.35 * Math.abs(Math.sin(pulseT)));
        speakRaf = requestAnimationFrame(anim);
      };

      utt.onstart = () => anim();
      utt.onend = () => {
        if (stopBtn) stopBtn.disabled = true;
        window.UltronOrb && window.UltronOrb.setState("standby");
        resolve();
      };
      utt.onerror = () => {
        if (stopBtn) stopBtn.disabled = true;
        window.UltronOrb && window.UltronOrb.setState("standby");
        resolve();
      };
      window.speechSynthesis.speak(utt);
    });
  }

  async function speak(rawText) {
    if (muted) return;
    const text = cleanTextForSpeech(rawText);
    if (!text) return;
    stopSpeaking();

    const voiceSelect = document.getElementById("voice-select");
    const voiceId = voiceSelect ? voiceSelect.value : "";
    const stopBtn = document.getElementById("btn-stop-speak");

    try {
      const resp = await fetch("/api/tts", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ text, voiceId, engine: "auto" })
      });

      if (!resp.ok) {
        await speakWebSpeech(text);
        return;
      }

      const engine = resp.headers.get("X-Voice-Engine") || "neural";
      const warning = resp.headers.get("X-Voice-Warning") || "";
      updateVoiceEngineBadge(engine === "elevenlabs" ? "ELEVENLABS" : "GEMINI NEURAL", warning);

      const blob = await resp.blob();
      const url = URL.createObjectURL(blob);
      const audio = new Audio(url);
      currentAudio = audio;
      if (stopBtn) stopBtn.disabled = false;
      window.UltronOrb && window.UltronOrb.setState("speaking");

      let t = 0;
      const pulse = () => {
        if (!currentAudio || currentAudio.paused) return;
        t += 0.28;
        window.UltronOrb && window.UltronOrb.setEnergy(0.38 + 0.42 * Math.abs(Math.sin(t) * Math.cos(t * 0.7)));
        speakRaf = requestAnimationFrame(pulse);
      };

      await new Promise((resolve) => {
        audio.onplay = () => pulse();
        audio.onended = () => {
          URL.revokeObjectURL(url);
          currentAudio = null;
          if (stopBtn) stopBtn.disabled = true;
          window.UltronOrb && window.UltronOrb.setState("standby");
          resolve();
        };
        audio.onerror = async () => {
          URL.revokeObjectURL(url);
          currentAudio = null;
          await speakWebSpeech(text);
          resolve();
        };
        audio.play().catch(async () => {
          await speakWebSpeech(text);
          resolve();
        });
      });
    } catch (_) {
      await speakWebSpeech(text);
    }
  }

  function handleTranscript(text) {
    const clean = (text || "").trim();
    if (!clean) return;

    if (handsFree) {
      const lower = clean.toLowerCase();
      const wakeMatch = lower.match(/\b(?:hey\s+)?ultron\b[,\s:]*(.*)/i);
      if (wakeMatch) {
        const cmd = (wakeMatch[1] || "").trim();
        if (cmd) {
          awaitFollowUp = false;
          setTranscript("Command: " + cmd);
          onCommandCb && onCommandCb(cmd);
        } else {
          awaitFollowUp = true;
          setTranscript("Wake word detected. Listening for command...");
          speak("Yes Commander. Listening.");
        }
        return;
      }
      if (awaitFollowUp) {
        awaitFollowUp = false;
        setTranscript("Command: " + clean);
        onCommandCb && onCommandCb(clean);
      } else {
        setTranscript("Standby (say 'Hey Ultron'): " + clean);
      }
      return;
    }

    setTranscript("Captured: " + clean);
    onCommandCb && onCommandCb(clean);
  }

  function startListening() {
    if (!SpeechRec) {
      setTranscript("SpeechRecognition unsupported in this browser. Type below or use Chrome/Edge.");
      return;
    }
    stopSpeaking();
    if (isListening && recognition) {
      stopListening();
      return;
    }

    recognition = new SpeechRec();
    recognition.lang = "en-US";
    recognition.interimResults = true;
    recognition.continuous = handsFree;

    recognition.onstart = () => {
      isListening = true;
      window.UltronOrb && window.UltronOrb.setState("listening");
      setTranscript(handsFree ? "Hands-free active. Say 'Hey Ultron'..." : "Listening...");
      startMicMeter();
    };

    recognition.onresult = (event) => {
      let interim = "";
      let finalStr = "";
      for (let i = event.resultIndex; i < event.results.length; i++) {
        const res = event.results[i];
        if (res.isFinal) finalStr += res[0].transcript + " ";
        else interim += res[0].transcript;
      }
      if (interim) setTranscript(interim);
      if (finalStr.trim()) {
        handleTranscript(finalStr.trim());
      }
    };

    recognition.onerror = (ev) => {
      if (ev.error !== "no-speech" && ev.error !== "aborted") {
        setTranscript("Mic notice: " + ev.error);
      }
    };

    recognition.onend = () => {
      if (handsFree && isListening) {
        try { recognition.start(); } catch (_) {}
      } else {
        isListening = false;
        stopMicMeter();
        window.UltronOrb && window.UltronOrb.setState("standby");
      }
    };

    try { recognition.start(); } catch (_) {}
  }

  function stopListening() {
    isListening = false;
    stopMicMeter();
    if (recognition) {
      try { recognition.stop(); } catch (_) {}
    }
    window.UltronOrb && window.UltronOrb.setState("standby");
  }

  function toggleHandsFree() {
    handsFree = !handsFree;
    const btn = document.getElementById("btn-handsfree");
    if (btn) btn.setAttribute("aria-pressed", String(handsFree));
    if (handsFree) {
      stopListening();
      startListening();
    } else {
      stopListening();
      setTranscript("Hands-free paused. Tap the orb to speak.");
    }
  }

  function toggleMute() {
    muted = !muted;
    const btn = document.getElementById("btn-mute");
    if (btn) {
      btn.textContent = muted ? "🔇" : "🔊";
      btn.classList.toggle("muted", muted);
    }
    if (muted) stopSpeaking();
  }

  window.UltronVoice = {
    init(onCommand) { onCommandCb = onCommand; },
    startListening,
    stopListening,
    toggleHandsFree,
    toggleMute,
    speak,
    stopSpeaking,
    setTranscript,
    isListening: () => isListening
  };
})();