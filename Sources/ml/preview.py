"""Live drafts from a rolling audio window using the unchanged cached model.

Normal full-attention decoding avoids the severe accuracy loss of the installed
library's streaming approximation. Only eight seconds of preview PCM are kept;
the independent AAC recording still supplies the complete final transcription.
"""

from __future__ import annotations

import base64
from typing import Any

from .loader import load_parakeet_model
from .parakeet import extract_parakeet_text, release_gpu_cache

# Conservative silence floor (~-52 dBFS) so whispered words still trigger preview
# while pauses/dead air skip redundant 8-second full-attention GPU decodes.
SILENCE_RMS_THRESHOLD = 0.0025
PREVIEW_WINDOW_SAMPLES = 16000 * 8


def merge_preview_tokens(previous, incoming, window_start):
    """Retain words leaving the audio window, replacing its overlapping draft.

    An aligned token run anchors the join even when the window starts inside a
    word. Times disambiguate repeated phrases. No additional inference is done.
    """
    if not incoming:
        return previous
    if not previous or window_start == 0:
        return incoming
    if previous[-1].end <= incoming[0].start:
        return previous + incoming
    best = (0, 0, 0)
    # Tokens that ended before the window cannot anchor the join: incoming
    # tokens start at window_start. Scanning only the recent tail keeps the
    # per-append cost bounded for hours-long sessions; time-ordered tokens
    # place all matchable candidates there, and the time-boundary fallback
    # below already covers the no-anchor case.
    first = len(previous)
    while first > 0 and previous[first - 1].end > window_start - 1.0:
        first -= 1
    for i in range(first, len(previous)):
        if previous[i].end < window_start:
            continue
        for j, new in enumerate(incoming):
            run = 0
            while i + run < len(previous) and j + run < len(incoming):
                a, b = previous[i + run], incoming[j + run]
                if a.id != b.id or abs(a.start - b.start) > 0.6:
                    break
                run += 1
            if run > best[0]:
                best = (run, i, j)
    if best[0] >= 2:
        return previous[:best[1]] + incoming[best[2]:]
    # With no reliable textual anchor, join once at a time boundary in the
    # overlap. The independently recorded final pass remains authoritative.
    cutoff = (previous[-1].end + incoming[0].start) / 2
    return [t for t in previous if t.end <= cutoff] + [t for t in incoming if t.end > cutoff]


class PreviewSessions:
    def __init__(self, loader=None):
        self.loader = loader or load_parakeet_model
        self.session_id = None
        self.model = None
        self._ring = None
        self._ring_len = 0
        self.samples_seen = 0
        self.tokens = []
        self.sequence = 0
        self._committed_count = 0
        self._committed_text = ""
        self._heard_speech = False
        self._trailing_quiet_decoded = False

    def start(self, session_id: str, repo: str) -> dict[str, Any]:
        if not isinstance(session_id, str) or not session_id:
            raise ValueError("session_id is required")
        self.clear()
        self.model = self.loader(repo)
        self.session_id = session_id
        return {"success": True}

    def _split_text(self, offset: float) -> tuple[str, str]:
        safe_boundary = max(0.0, offset - 1.0)
        if self._committed_count > len(self.tokens):
            self._committed_count = 0
            self._committed_text = ""
        # Advance immutable prefix for tokens well behind the rolling window.
        newly_committed = []
        while self._committed_count < len(self.tokens) and self.tokens[self._committed_count].end <= safe_boundary:
            newly_committed.append(self.tokens[self._committed_count].text)
            self._committed_count += 1
        if newly_committed:
            self._committed_text += "".join(newly_committed)

        tail_stable = []
        draft_parts = []
        for token in self.tokens[self._committed_count:]:
            if token.end <= offset:
                tail_stable.append(token.text)
            else:
                draft_parts.append(token.text)
        stable = self._committed_text + "".join(tail_stable)
        draft = "".join(draft_parts)
        return stable, draft

    def append(self, session_id: str, sequence: int, audio_b64: str) -> dict[str, Any]:
        if session_id != self.session_id or self.model is None:
            return {"active": False, "stable": "", "draft": ""}
        if sequence != self.sequence:
            raise ValueError("Preview audio arrived out of order")
        raw = base64.b64decode(audio_b64, validate=True)
        if not raw or len(raw) % 4 or len(raw) > PREVIEW_WINDOW_SAMPLES * 4:
            raise ValueError("Preview requires up to eight seconds of mono 16 kHz Float32 PCM")
        import numpy as np

        samples = np.frombuffer(raw, dtype="<f4")
        if not np.isfinite(samples).all():
            raise ValueError("Preview audio contains non-finite samples")
        if self._ring is None:
            self._ring = np.empty(PREVIEW_WINDOW_SAMPLES, dtype="<f4")
            self._ring_len = 0
        count = len(samples)
        if count >= PREVIEW_WINDOW_SAMPLES:
            self._ring[:] = samples[-PREVIEW_WINDOW_SAMPLES:]
            self._ring_len = PREVIEW_WINDOW_SAMPLES
        elif self._ring_len + count <= PREVIEW_WINDOW_SAMPLES:
            self._ring[self._ring_len:self._ring_len + count] = samples
            self._ring_len += count
        else:
            keep = PREVIEW_WINDOW_SAMPLES - count
            self._ring[:keep] = self._ring[self._ring_len - keep:self._ring_len]
            self._ring[keep:] = samples
            self._ring_len = PREVIEW_WINDOW_SAMPLES
        self.samples_seen += count
        offset = max(0, self.samples_seen - self._ring_len) / 16000

        rms = float(np.sqrt(np.mean(samples * samples)))
        is_quiet = rms < SILENCE_RMS_THRESHOLD
        if not is_quiet:
            self._heard_speech = True
            self._trailing_quiet_decoded = False
        elif not self._heard_speech or self._trailing_quiet_decoded:
            # Pure silence before speech or continued pause after a settled trailing chunk:
            # skip GPU work while keeping token stability and sequence numbers up to date.
            self.sequence += 1
            stable, draft = self._split_text(offset)
            return {
                "active": True,
                "stable": stable,
                "draft": draft if stable else draft.lstrip(),
            }
        else:
            # Run one trailing pass after speech ends so the final syllable settles.
            self._trailing_quiet_decoded = True

        import mlx.core as mx
        from parakeet_mlx.audio import get_logmel

        window = self._ring[:self._ring_len]
        mel = get_logmel(mx.array(window), self.model.preprocessor_config)
        result = self.model.generate(mel)
        from dataclasses import replace
        incoming = [replace(token, start=token.start + offset) for token in result[0].tokens]
        self.tokens = merge_preview_tokens(self.tokens, incoming, offset)
        stable, draft = self._split_text(offset)
        if not self.tokens:
            draft = extract_parakeet_text(result)
        self.sequence += 1
        return {
            "active": True,
            "stable": stable,
            "draft": draft if stable else draft.lstrip(),
        }

    def clear(self, session_id: str | None = None) -> dict[str, Any]:
        if session_id is None or session_id == self.session_id:
            self.model = None
            self._ring = None
            self._ring_len = 0
            self.samples_seen = 0
            self.tokens = []
            self.session_id = None
            self.sequence = 0
            self._committed_count = 0
            self._committed_text = ""
            self._heard_speech = False
            self._trailing_quiet_decoded = False
            release_gpu_cache()
        return {"success": True}


sessions = PreviewSessions()
