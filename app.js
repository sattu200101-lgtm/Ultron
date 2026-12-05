(function () {
  const state = {
    history: [],
    memories: [],
    calendar: [],
    contacts: [],
    calls: [],
    meets: [],
    callTimerId: null
  };

  const $ = (id) => document.getElementById(id);

  function esc(str) {
    return String(str || "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function formatRichText(text) {
    let html = esc(text || "");
    html = html.replace(/```([\s\S]*?)```/g, (_, code) => `<pre><code>${code.trim()}</code></pre>`);
    html = html.replace(/`([^`]+)`/g, "<code>$1</code>");
    html = html.replace(/\*\*([^*]+)\*\*/g, "<strong>$1</strong>");
    return html;
  }

  async function api(url, opts = {}) {
    const res = await fetch(url, {
      headers: { "Content-Type": "application/json" },
      ...opts
    });
    const data = await res.json().catch(() => ({}));
    if (!res.ok && !data.reply) {
      throw new Error(data.error || `HTTP ${res.status}`);
    }
    return data;
  }

  function switchTab(tabName) {
    document.querySelectorAll(".tool-tab").forEach((b) => {
      b.classList.toggle("active", b.dataset.tab === tabName);
    });
    document.querySelectorAll(".tool-pane").forEach((p) => {
      p.classList.toggle("active", p.id === "tab-" + tabName);
    });
  }

  function startClock() {
    const el = $("hud-clock");
    const tick = () => {
      if (el) el.textContent = new Date().toLocaleTimeString([], { hour12: false });
    };
    tick();
    setInterval(tick, 1000);
  }

  function renderYouTubeResults(videos) {
    const list = $("yt-results");
    if (!list) return;
    if (!videos || !videos.length) {
      list.innerHTML = `<div class="empty-state">No YouTube results found.</div>`;
      return;
    }
    list.innerHTML = videos.map((v) => `
      <div class="tool-card yt-card" data-vid="${esc(v.videoId)}" data-title="${esc(v.title)}" data-url="${esc(v.url)}">
        <img class="yt-thumb" src="${esc(v.thumbnail)}" alt="thumb" />
        <div style="min-width:0;flex:1;">
          <div class="card-title">${esc(v.title)}</div>
          <div class="card-sub">${esc(v.channel)} ${v.duration ? "• " + esc(v.duration) : ""} ${v.views ? "• " + esc(v.views) : ""}</div>
        </div>
      </div>
    `).join("");

    list.querySelectorAll(".yt-card").forEach((card) => {
      card.addEventListener("click", () => {
        playYouTubeVideo({
          videoId: card.dataset.vid,
          title: card.dataset.title,
          url: card.dataset.url
        });
      });
    });
  }

  function playYouTubeVideo(video) {
    if (!video || !video.videoId) return;
    switchTab("youtube");
    $("yt-player-wrap").classList.remove("hidden");
    $("yt-now-playing").textContent = video.title || "YouTube Player";
    $("yt-ext-link").href = video.url || `https://www.youtube.com/watch?v=${video.videoId}`;
    $("yt-iframe").src = `https://www.youtube.com/embed/${encodeURIComponent(video.videoId)}?autoplay=1&rel=0`;
  }

  async function refreshCalendar() {
    try {
      const items = await api("/api/calendar");
      state.calendar = Array.isArray(items) ? items : [];
      $("count-cal").textContent = String(state.calendar.length);
      const list = $("cal-list");
      if (!state.calendar.length) {
        list.innerHTML = `<div class="empty-state">No scheduled events. Say "Schedule a meeting tomorrow at 3 PM".</div>`;
        return;
      }
      list.innerHTML = state.calendar.map((e) => {
        const dt = e.startIso ? new Date(e.startIso).toLocaleString([], { dateStyle: "medium", timeStyle: "short" }) : "";
        const gcal = e.googleCalendarUrl || `https://calendar.google.com/calendar/render?action=TEMPLATE&text=${encodeURIComponent(e.title || "")}`;
        return `
          <div class="tool-card">
            <div class="card-row">
              <span class="card-title">${esc(e.title)}</span>
              <button class="mini-btn del-evt" data-id="${esc(e.id)}" title="Delete">✕</button>
            </div>
            <div class="card-sub">🕒 ${esc(dt)} ${e.location ? "• " + esc(e.location) : ""}</div>
            ${e.description ? `<div class="card-sub">${esc(e.description)}</div>` : ""}
            <div class="card-row">
              <a href="${esc(gcal)}" target="_blank" rel="noopener" class="mini-btn">Google Cal ↗</a>
              ${e.meetUrl ? `<a href="${esc(e.meetUrl)}" target="_blank" rel="noopener" class="btn-orange-sm">Join Meet ↗</a>` : ""}
            </div>
          </div>
        `;
      }).join("");
      list.querySelectorAll(".del-evt").forEach((btn) => {
        btn.addEventListener("click", async () => {
          await api(`/api/calendar?id=${encodeURIComponent(btn.dataset.id)}`, { method: "DELETE" });
          refreshCalendar();
        });
      });
    } catch (_) {}
  }

  async function refreshComms() {
    try {
      const [contacts, calls, meets] = await Promise.all([
        api("/api/contacts"),
        api("/api/calls"),
        api("/api/meets")
      ]);
      state.contacts = Array.isArray(contacts) ? contacts : [];
      state.calls = Array.isArray(calls) ? calls : [];
      state.meets = Array.isArray(meets) ? meets : [];

      const cList = $("contacts-list");
      if (!state.contacts.length) {
        cList.innerHTML = `<div class="empty-state">No contacts yet. Add one above or ask Ultron to save a contact.</div>`;
      } else {
        cList.innerHTML = state.contacts.map((c) => `
          <div class="tool-card">
            <div class="card-row">
              <div>
                <div class="card-title">${esc(c.name)}</div>
                <div class="card-sub">${esc(c.phone || c.email || "No number")}</div>
              </div>
              <div style="display:flex;gap:5px;">
                <button class="mini-btn dial-btn" data-target="${esc(c.name)}" data-mode="voice" title="Voice Call">📞</button>
                <button class="mini-btn dial-btn" data-target="${esc(c.name)}" data-mode="video" title="Video Meet Call">📹</button>
                <button class="mini-btn del-cnt" data-id="${esc(c.id)}" title="Delete">✕</button>
              </div>
            </div>
          </div>
        `).join("");
        cList.querySelectorAll(".dial-btn").forEach((b) => {
          b.addEventListener("click", async () => {
            const res = await api("/api/calls", {
              method: "POST",
              body: JSON.stringify({ target: b.dataset.target, mode: b.dataset.mode })
            });
            if (res.call) openCallOverlay(res.call);
            refreshComms();
          });
        });
        cList.querySelectorAll(".del-cnt").forEach((b) => {
          b.addEventListener("click", async () => {
            await api(`/api/contacts?id=${encodeURIComponent(b.dataset.id)}`, { method: "DELETE" });
            refreshComms();
          });
        });
      }

      const logEl = $("comms-log");
      const combined = [
        ...state.calls.map((c) => ({ kind: "call", ts: c.timestamp, title: `${c.mode === "video" ? "📹" : "📞"} ${c.targetName}`, sub: c.phone || c.email || c.status, url: c.dialUri })),
        ...state.meets.map((m) => ({ kind: "meet", ts: m.createdAt, title: `🎥 ${m.title}`, sub: m.scheduledFor || "Instant Meet", url: m.meetUrl }))
      ].sort((a, b) => String(b.ts || "").localeCompare(String(a.ts || ""))).slice(0, 10);

      logEl.innerHTML = combined.length ? combined.map((item) => `
        <div class="tool-card">
          <div class="card-row">
            <div>
              <div class="card-title">${esc(item.title)}</div>
              <div class="card-sub">${esc(item.sub)}</div>
            </div>
            ${item.url ? `<a href="${esc(item.url)}" target="_blank" rel="noopener" class="mini-btn">Open ↗</a>` : ""}
          </div>
        </div>
      `).join("") : `<div class="empty-state">No recent calls or Meet sessions.</div>`;
    } catch (_) {}
  }

  async function refreshMemory() {
    try {
      const items = await api("/api/memory");
      state.memories = Array.isArray(items) ? items : [];
      $("count-mem").textContent = String(state.memories.length);
      renderMemoryList();
    } catch (_) {}
  }

  function renderMemoryList() {
    const q = ($("mem-filter")?.value || "").toLowerCase();
    const filtered = state.memories.filter((m) =>
      !q || String(m.content).toLowerCase().includes(q) || String(m.category).toLowerCase().includes(q)
    );
    const list = $("mem-list");
    if (!filtered.length) {
      list.innerHTML = `<div class="empty-state">No memories match. Tell Ultron anything to remember!</div>`;
      return;
    }
    list.innerHTML = filtered.map((m) => `
      <div class="tool-card">
        <div class="card-row">
          <span class="cat-tag">${esc(m.category)}</span>
          <button class="mini-btn del-mem" data-id="${esc(m.id)}" title="Forget">✕</button>
        </div>
        <div class="card-title" style="font-weight:500;">${esc(m.content)}</div>
      </div>
    `).join("");
    list.querySelectorAll(".del-mem").forEach((b) => {
      b.addEventListener("click", async () => {
        await api(`/api/memory?id=${encodeURIComponent(b.dataset.id)}`, { method: "DELETE" });
        refreshMemory();
      });
    });
  }
  function openCallOverlay(call) {
    if (!call) return;
    switchTab("comms");
    $("call-mode-tag").textContent = call.mode === "video" ? "VIDEO MEET LINK READY" : "VOICE CALL INITIATED";
    $("call-target-name").textContent = call.targetName || "Unknown Target";
    $("call-target-sub").textContent = call.phone || call.email || "Direct Link";
    const extBtn = $("call-external-btn");
    if (call.dialUri) {
      extBtn.href = call.dialUri;
      extBtn.classList.remove("hidden");
    } else {
      extBtn.classList.add("hidden");
    }
    $("call-overlay").classList.remove("hidden");
    let secs = 0;
    if (state.callTimerId) clearInterval(state.callTimerId);
    $("call-timer").textContent = "00:00";
    state.callTimerId = setInterval(() => {
      secs++;
      const mm = String(Math.floor(secs / 60)).padStart(2, "0");
      const ss = String(secs % 60).padStart(2, "0");
      $("call-timer").textContent = `${mm}:${ss}`;
    }, 1000);
  }

  function closeCallOverlay() {
    $("call-overlay").classList.add("hidden");
    if (state.callTimerId) { clearInterval(state.callTimerId); state.callTimerId = null; }
  }

  function appendMessage(msg) {
    const stream = $("chat-stream");
    const div = document.createElement("div");
    div.className = "msg " + (msg.role === "user" ? "user" : "assistant");

    const ts = msg.timestamp ? new Date(msg.timestamp).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" }) : new Date().toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" });
    const sender = msg.role === "user" ? "COMMANDER" : "ULTRON";

    const badges = Array.isArray(msg.tools) && msg.tools.length
      ? `<div class="tool-badges">${msg.tools.map((t) => `<span class="tool-badge">⚡ ${esc(t.name)}</span>`).join("")}</div>`
      : "";

    let actionLinks = "";
    if (Array.isArray(msg.uiActions)) {
      msg.uiActions.forEach((a) => {
        if (a.type === "meet_launch" && a.meet?.meetUrl) {
          actionLinks += `<a class="btn-orange-sm" href="${esc(a.meet.meetUrl)}" target="_blank" rel="noopener">📹 Join Google Meet ↗</a>`;
        }
        if (a.type === "calendar_updated" && a.event?.googleCalendarUrl) {
          actionLinks += `<a class="mini-btn" href="${esc(a.event.googleCalendarUrl)}" target="_blank" rel="noopener">📅 Open in Google Calendar ↗</a>`;
        }
        if (a.type === "youtube_play" && a.video?.url) {
          actionLinks += `<a class="mini-btn" href="${esc(a.video.url)}" target="_blank" rel="noopener">▶ Watch on YouTube ↗</a>`;
        }
      });
    }

    div.innerHTML = `
      <div class="msg-meta">
        <span class="msg-sender">${sender}</span>
        <span>${esc(ts)}</span>
      </div>
      ${badges}
      <div class="msg-bubble">${formatRichText(msg.text)}</div>
      <div class="msg-actions">
        ${msg.role !== "user" ? `<button type="button" class="mini-btn speak-again">🔊 Speak</button>` : ""}
        <button type="button" class="mini-btn copy-msg">Copy</button>
        ${actionLinks}
      </div>
    `;

    const speakBtn = div.querySelector(".speak-again");
    if (speakBtn) speakBtn.addEventListener("click", () => window.UltronVoice.speak(msg.text));
    const copyBtn = div.querySelector(".copy-msg");
    if (copyBtn) copyBtn.addEventListener("click", () => navigator.clipboard?.writeText(msg.text || ""));

    stream.appendChild(div);
    stream.scrollTop = stream.scrollHeight;
  }

  function handleUiActions(actions) {
    if (!Array.isArray(actions)) return;
    actions.forEach((a) => {
      if (a.type === "youtube_results") {
        switchTab("youtube");
        renderYouTubeResults(a.videos || []);
      } else if (a.type === "youtube_play") {
        playYouTubeVideo(a.video);
      } else if (a.type === "calendar_updated") {
        refreshCalendar();
      } else if (a.type === "meet_launch" || a.type === "meet_created") {
        switchTab("comms");
        refreshComms();
      } else if (a.type === "contacts_updated") {
        refreshComms();
      } else if (a.type === "call_start") {
        refreshComms();
        openCallOverlay(a.call);
      } else if (a.type === "memory_updated") {
        refreshMemory();
      }
    });
  }

  async function sendMessage(text) {
    const clean = (text || "").trim();
    if (!clean) return;
    const input = $("chat-input");
    if (input) input.value = "";

    const userMsg = { role: "user", text: clean, timestamp: new Date().toISOString() };
    appendMessage(userMsg);

    window.UltronOrb && window.UltronOrb.setState("thinking");
    const sendBtn = $("btn-send");
    if (sendBtn) sendBtn.disabled = true;

    try {
      const model = $("model-select")?.value || "";
      const voiceMode = Boolean($("chk-voice-concise")?.checked);
      const historySlice = state.history.slice(-16).map((m) => ({ role: m.role, text: m.text }));

      const res = await api("/api/chat", {
        method: "POST",
        body: JSON.stringify({ message: clean, history: historySlice, model, voiceMode })
      });

      const assistantMsg = {
        role: "assistant",
        text: res.reply || "Done.",
        tools: res.toolsCalled || [],
        uiActions: res.uiActions || [],
        timestamp: new Date().toISOString()
      };
      state.history.push(userMsg, assistantMsg);
      appendMessage(assistantMsg);
      handleUiActions(res.uiActions);
      window.UltronVoice.speak(assistantMsg.text);
    } catch (err) {
      window.UltronOrb && window.UltronOrb.setState("standby");
      appendMessage({ role: "assistant", text: `Neural core error: ${err.message}`, timestamp: new Date().toISOString() });
    } finally {
      if (sendBtn) sendBtn.disabled = false;
    }
  }

  async function loadVoicesAndConfig() {
    try {
      const [health, voices, cfg] = await Promise.all([
        api("/api/health"),
        api("/api/voices"),
        api("/api/config")
      ]);
      $("core-status-text").textContent = health.brainConfigured ? "CORE ONLINE" : "KEY NEEDED";
      if (cfg.geminiModel && $("model-select")) $("model-select").value = cfg.geminiModel;
      if (cfg.geminiTtsVoice && $("set-gemini-voice")) $("set-gemini-voice").value = cfg.geminiTtsVoice;
      $("masked-gemini").textContent = cfg.geminiKeyMasked ? `(${cfg.geminiKeyMasked})` : "";
      $("masked-el").textContent = cfg.elevenlabsKeyMasked ? `(${cfg.elevenlabsKeyMasked})` : "";

      const vSel = $("voice-select");
      if (vSel) {
        const opts = [];
        if (Array.isArray(voices.gemini)) {
          opts.push(`<optgroup label="Gemini Neural Voices (Active)">`);
          voices.gemini.forEach((v) => opts.push(`<option value="${esc(v.voice_id)}">${esc(v.name)}</option>`));
          opts.push(`</optgroup>`);
        }
        if (Array.isArray(voices.elevenlabs) && voices.elevenlabs.length) {
          opts.push(`<optgroup label="ElevenLabs Voices">`);
          voices.elevenlabs.forEach((v) => opts.push(`<option value="${esc(v.voice_id)}">${esc(v.name)} (${esc(v.accent)})</option>`));
          opts.push(`</optgroup>`);
        }
        vSel.innerHTML = opts.join("");
        vSel.value = "gemini:" + (cfg.geminiTtsVoice || "Charon");
      }
    } catch (_) {
      $("core-status-text").textContent = "OFFLINE";
    }
  }

  async function loadHistory() {
    try {
      const hist = await api("/api/history");
      state.history = Array.isArray(hist) ? hist : [];
      const stream = $("chat-stream");
      stream.innerHTML = "";
      if (!state.history.length) {
        appendMessage({
          role: "assistant",
          text: "ULTRON neural core online, Commander. Tap the reactor orb to speak, enable Hands-Free mode, or ask me anything in chat. I control YouTube, Calendar, Google Meet, Calls, and persistent Memory.",
          timestamp: new Date().toISOString()
        });
      } else {
        state.history.forEach(appendMessage);
      }
    } catch (_) {}
  }

  function wireEvents() {
    document.querySelectorAll(".tool-tab").forEach((btn) => {
      btn.addEventListener("click", () => switchTab(btn.dataset.tab));
    });

    $("btn-mic").addEventListener("click", () => window.UltronVoice.startListening());
    $("btn-composer-mic").addEventListener("click", () => window.UltronVoice.startListening());
    $("btn-handsfree").addEventListener("click", () => window.UltronVoice.toggleHandsFree());
    $("btn-stop-speak").addEventListener("click", () => window.UltronVoice.stopSpeaking());
    $("btn-mute").addEventListener("click", () => window.UltronVoice.toggleMute());

    $("chat-form").addEventListener("submit", (e) => {
      e.preventDefault();
      sendMessage($("chat-input").value);
    });

    document.querySelectorAll(".cmd-chip").forEach((chip) => {
      chip.addEventListener("click", () => sendMessage(chip.dataset.prompt));
    });

    $("btn-clear-chat").addEventListener("click", async () => {
      await api("/api/history", { method: "DELETE" });
      state.history = [];
      loadHistory();
    });

    $("yt-search-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const q = $("yt-query").value.trim();
      if (!q) return;
      const res = await api(`/api/youtube?q=${encodeURIComponent(q)}`);
      renderYouTubeResults(res.videos || []);
    });

    $("yt-close-player").addEventListener("click", () => {
      $("yt-iframe").src = "";
      $("yt-player-wrap").classList.add("hidden");
    });

    $("btn-toggle-evt-form").addEventListener("click", () => $("cal-form").classList.toggle("hidden"));
    $("cal-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      await api("/api/calendar", {
        method: "POST",
        body: JSON.stringify({
          title: $("cal-title").value,
          startIso: $("cal-start").value,
          description: $("cal-desc").value,
          withMeet: $("cal-meet").checked
        })
      });
      $("cal-form").reset();
      $("cal-form").classList.add("hidden");
      refreshCalendar();
      refreshComms();
    });

    $("btn-instant-meet").addEventListener("click", async () => {
      const res = await api("/api/meets", {
        method: "POST",
        body: JSON.stringify({ title: "Ultron Instant Meet", scheduledFor: new Date().toISOString() })
      });
      refreshComms();
      if (res.meet?.meetUrl) window.open(res.meet.meetUrl, "_blank", "noopener");
    });

    $("btn-toggle-cnt-form").addEventListener("click", () => $("cnt-form").classList.toggle("hidden"));
    $("cnt-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      await api("/api/contacts", {
        method: "POST",
        body: JSON.stringify({
          name: $("cnt-name").value,
          phone: $("cnt-phone").value,
          email: $("cnt-email").value
        })
      });
      $("cnt-form").reset();
      $("cnt-form").classList.add("hidden");
      refreshComms();
    });

    $("mem-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      const content = $("mem-input").value.trim();
      if (!content) return;
      await api("/api/memory", {
        method: "POST",
        body: JSON.stringify({ category: $("mem-cat").value, content, importance: "high" })
      });
      $("mem-input").value = "";
      refreshMemory();
    });
    $("mem-filter").addEventListener("input", renderMemoryList);

    $("call-hangup-btn").addEventListener("click", closeCallOverlay);

    $("btn-settings").addEventListener("click", () => $("settings-modal").classList.remove("hidden"));
    $("btn-close-settings").addEventListener("click", () => $("settings-modal").classList.add("hidden"));
    $("settings-form").addEventListener("submit", async (e) => {
      e.preventDefault();
      await api("/api/config", {
        method: "POST",
        body: JSON.stringify({
          geminiApiKey: $("set-gemini-key").value.trim(),
          elevenlabsApiKey: $("set-el-key").value.trim(),
          geminiTtsVoice: $("set-gemini-voice").value,
          geminiModel: $("model-select").value
        })
      });
      $("set-gemini-key").value = "";
      $("set-el-key").value = "";
      $("settings-modal").classList.add("hidden");
      loadVoicesAndConfig();
    });
  }

  window.UltronVoice.init((spokenCommand) => sendMessage(spokenCommand));
  startClock();
  wireEvents();
  loadVoicesAndConfig();
  loadHistory();
  refreshCalendar();
  refreshComms();
  refreshMemory();
})();
