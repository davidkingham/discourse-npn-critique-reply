import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import { schedule } from "@ember/runloop";
import { service } from "@ember/service";
import { lookupUncachedUploadUrls } from "pretty-text/upload-short-url";
import { ajax } from "discourse/lib/ajax";
import { extractError } from "discourse/lib/ajax-error";
import getURL from "discourse/lib/get-url";
import DButton from "discourse/ui-kit/d-button";
import dConcatClass from "discourse/ui-kit/helpers/d-concat-class";
import { i18n } from "discourse-i18n";
import { uploadVisualNotesBlob } from "../lib/npn-critique-reply-visual-notes";
import {
  formatVoiceNoteTime,
  isExtensionAuthorized,
  pickRecordingFormat,
  VOICE_NOTE_BITS_PER_SECOND,
  voiceNoteFilename,
} from "../lib/npn-critique-reply-voice-note";

const PHASE_IDLE = "idle";
const PHASE_REQUESTING = "requesting";
const PHASE_RECORDING = "recording";
const PHASE_UPLOADING = "uploading";

// Voice note recorder for the Critique Workspace (experimental spike).
//
// Records the microphone only — never the screen or camera — uploads the
// result through the standard uploads endpoint, and hands the upload to
// the parent via @onChange. The parent owns the recorded note
// (@voiceNote) and decides how it goes into the reply.
//
// Args:
//   @voiceNote   { uploadId, url, shortUrl, durationSeconds } | null
//   @onChange    (voiceNote | null) => void
//   @topicId     used only to name the uploaded file
//   @onRecordingStart  () => void — the take has started
//   @onRecordingStop   ({ discarded }) => object | null — the take has
//                ended; whatever it returns is merged into the note
//                handed to @onChange (the workspace uses this to attach
//                the pointer timeline it captured alongside the audio)
//   @onBusyChange  (busy, { finish, discard }) => void — true while a take
//                is being recorded or uploaded, or couldn't be uploaded, i.e.
//                while closing would lose it. `finish()` ends the take as Stop
//                does, or uploads it again, and resolves to whether the parent
//                has it now. `discard()` throws it away
//   @capturesPointer   show the "your pointer is recorded too" hint
//   @disabled    true while the parent is posting
export default class NpnCritiqueVoiceRecorder extends Component {
  @service siteSettings;
  @service currentUser;

  @tracked elapsedSeconds = 0;
  @tracked errorMessage = null;
  // Playable URL resolved from a short URL when the note was restored
  // from a posted reply (which only carries `upload://…`).
  @tracked _resolvedUrl = null;
  @tracked _phase = PHASE_IDLE;
  // A take that couldn't be uploaded, with a URL to play it from. It is here
  // and nowhere else.
  @tracked _keptTake = null;
  _resolvedFor = null;

  _stream = null;
  _recorder = null;
  _chunks = [];
  _timer = null;
  _startedAt = 0;
  _discardOnStop = false;
  _takeOpen = false;
  // Counts the takes, so that an upload can tell whether its own is still wanted.
  _take = 0;
  _whenEnded = [];
  _destroyed = false;
  _element = null;
  _usesKeyboard = false;

  willDestroy() {
    super.willDestroy(...arguments);
    this._destroyed = true;
    this._discardOnStop = true;
    this._teardownCapture();
    this._letGo();
    this.args.onBusyChange?.(false);
    this._endWait(false);
  }

  get phase() {
    return this._phase;
  }

  set phase(phase) {
    this._keepFocus();
    this._phase = phase;
    this._reportBusy();
  }

  _reportBusy() {
    this.args.onBusyChange?.(
      this.isRecording || this.isUploading || !!this._keptTake,
      { finish: this.finishTake, discard: this.discardTake }
    );
  }

  get maxSeconds() {
    const configured = Number(
      this.siteSettings.npn_critique_reply_voice_note_max_seconds
    );
    return configured > 0 ? configured : 180;
  }

  get isIdle() {
    return this.phase === PHASE_IDLE;
  }

  get isRequesting() {
    return this.phase === PHASE_REQUESTING;
  }

  get isRecording() {
    return this.phase === PHASE_RECORDING;
  }

  get isUploading() {
    return this.phase === PHASE_UPLOADING;
  }

  // Also while the browser asks for the microphone, since Post would post this
  // note until a new take has begun.
  get hasNote() {
    return (
      (this.isIdle || this.isRequesting) &&
      !this._keptTake &&
      !!this.args.voiceNote
    );
  }

  get showKeptTake() {
    return this.isIdle && !!this._keptTake;
  }

  get showRecordButton() {
    return this.isIdle && !this._keptTake && !this.args.voiceNote;
  }

  // There is more to show than the button.
  get isOpen() {
    return !this.showRecordButton || !!this.errorMessage;
  }

  get recordingLabel() {
    return i18n("npn_critique_reply.modal.voice_note.recording", {
      elapsed: formatVoiceNoteTime(this.elapsedSeconds),
      max: formatVoiceNoteTime(this.maxSeconds),
    });
  }

  // For screen readers: that a take has started, and that it has ended. The
  // time in `recordingLabel` would be read out every second.
  get announcement() {
    if (this.isRequesting) {
      return i18n("npn_critique_reply.modal.voice_note.requesting");
    }
    if (this.isRecording) {
      return i18n("npn_critique_reply.modal.voice_note.recording", {
        elapsed: formatVoiceNoteTime(0),
        max: formatVoiceNoteTime(this.maxSeconds),
      });
    }
    if (this.isUploading) {
      return i18n("npn_critique_reply.modal.voice_note.uploading");
    }
    return "";
  }

  get playbackUrl() {
    const note = this.args.voiceNote;
    if (!note) {
      return null;
    }
    if (note.url) {
      return getURL(note.url);
    }
    if (note.shortUrl) {
      if (this._resolvedFor !== note.shortUrl) {
        this._resolveShortUrl(note.shortUrl);
      }
      return this._resolvedUrl;
    }
    return null;
  }

  // Restored notes only know their `upload://` short URL; ask core for
  // the real one so the preview player has something to load.
  async _resolveShortUrl(shortUrl) {
    this._resolvedFor = shortUrl;
    try {
      const uploads = await lookupUncachedUploadUrls([shortUrl], ajax);
      const url = uploads?.find((upload) => upload.short_url === shortUrl)
        ?.url;
      if (!this._destroyed && this._resolvedFor === shortUrl) {
        this._resolvedUrl = url ? getURL(url) : null;
      }
    } catch {
      // Preview only — the note is still attached and will post fine.
    }
  }

  @action
  registerElement(element) {
    this._element = element;
  }

  // Whether focus is here for the keyboard. The browser marks it then, as it
  // doesn't after a click.
  @action
  onFocusIn(event) {
    this._usesKeyboard = event.target.matches(":focus-visible");
  }

  // Focus moves to the next button while Enter is still down, and holding the
  // key must not press that one too. DButton answers the key itself, so stop it
  // before it gets there.
  @action
  onKeyDown(event) {
    this._usesKeyboard = true;
    if (event.key === "Enter" && event.repeat) {
      event.preventDefault();
      event.stopPropagation();
    }
  }

  // Every step has its own buttons. When the one that the keyboard is on goes,
  // focus would fall out of the workspace, and Tab doesn't lead back in. So the
  // recorder itself holds it until there is something to press again. Focus
  // that is elsewhere by now, such as in the editor, stays there.
  _keepFocus() {
    const element = this._element;
    if (!this._usesKeyboard || !element?.contains(document.activeElement)) {
      return;
    }
    element.focus({ preventScroll: true });
    schedule("afterRender", () => {
      if (document.activeElement === element) {
        element.querySelector("audio, button")?.focus();
      }
    });
  }

  // Also for "Record again". The earlier note stays with the parent until the
  // new take is uploaded.
  @action
  async startRecording() {
    if (!this.isIdle || this._keptTake || this.args.disabled) {
      return;
    }
    this.errorMessage = null;

    const format = navigator.mediaDevices?.getUserMedia
      ? pickRecordingFormat()
      : null;
    if (!format) {
      this.errorMessage = i18n(
        "npn_critique_reply.modal.voice_note.error_unsupported"
      );
      return;
    }
    // Fail before asking for the microphone, not after a three-minute
    // take, when the site would refuse the file anyway.
    if (
      !isExtensionAuthorized(
        format.extension,
        this.siteSettings,
        this.currentUser
      )
    ) {
      this.errorMessage = i18n(
        "npn_critique_reply.modal.voice_note.error_extension",
        { extension: format.extension }
      );
      return;
    }

    this.phase = PHASE_REQUESTING;
    let stream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({
        audio: { echoCancellation: true, noiseSuppression: true },
      });
    } catch (e) {
      if (!this._destroyed) {
        this.phase = PHASE_IDLE;
        this.errorMessage = this._captureErrorMessage(e);
      }
      return;
    }
    // The answer about the microphone can come after Post was pressed.
    if (this._destroyed || this.args.disabled) {
      stream.getTracks().forEach((track) => track.stop());
      if (!this._destroyed) {
        this.phase = PHASE_IDLE;
      }
      return;
    }

    try {
      this._stream = stream;
      this._chunks = [];
      this._discardOnStop = false;
      const recorder = new MediaRecorder(stream, {
        mimeType: format.mimeType,
        audioBitsPerSecond: VOICE_NOTE_BITS_PER_SECOND,
      });
      recorder.addEventListener("dataavailable", (event) => {
        if (event.data?.size) {
          this._chunks.push(event.data);
        }
      });
      recorder.addEventListener("stop", () => this._onRecorderStop(format));
      recorder.addEventListener("error", () => {
        this._discardOnStop = true;
        this._teardownCapture();
        if (!this._destroyed) {
          this.phase = PHASE_IDLE;
          this.errorMessage = i18n(
            "npn_critique_reply.modal.voice_note.error_generic"
          );
        }
        this._endWait(false);
      });
      this._recorder = recorder;
      recorder.start(1000);
      this._takeOpen = true;
      this.args.onRecordingStart?.();
    } catch {
      this._teardownCapture();
      this.phase = PHASE_IDLE;
      this.errorMessage = i18n(
        "npn_critique_reply.modal.voice_note.error_generic"
      );
      return;
    }

    this._startedAt = performance.now();
    this.elapsedSeconds = 0;
    this.phase = PHASE_RECORDING;
    this._timer = setInterval(() => this._tick(), 250);
  }

  @action
  stopRecording() {
    if (this._recorder && this._recorder.state !== "inactive") {
      this._recorder.stop();
    }
  }

  @action
  finishTake() {
    const ended = new Promise((resolve) => this._whenEnded.push(resolve));
    if (this.isRecording) {
      this.stopRecording();
    } else if (this.showKeptTake) {
      this._upload(this._keptTake);
    }
    return ended;
  }

  _endWait(attached) {
    this._whenEnded.splice(0).forEach((resolve) => resolve(attached));
  }

  @action
  discardTake() {
    this._take++;
    this._discardOnStop = true;
    this._teardownCapture();
    this._letGo();
    this.errorMessage = null;
    this.phase = PHASE_IDLE;
    this._endWait(false);
  }

  @action
  retryUpload() {
    if (this.showKeptTake && !this.args.disabled) {
      this._upload(this._keptTake);
    }
  }

  // An earlier note of the parent's is back then.
  @action
  removeKeptTake() {
    if (this.args.disabled) {
      return;
    }
    this._keepFocus();
    this.errorMessage = null;
    this._letGo();
    this._reportBusy();
  }

  _letGo() {
    if (this._keptTake) {
      URL.revokeObjectURL(this._keptTake.url);
      this._keptTake = null;
    }
  }

  @action
  removeNote() {
    if (this.args.disabled) {
      return;
    }
    this.errorMessage = null;
    this._keepFocus();
    this.args.onChange?.(null);
  }

  _tick() {
    if (this._destroyed) {
      return;
    }
    const elapsed = (performance.now() - this._startedAt) / 1000;
    this.elapsedSeconds = Math.min(elapsed, this.maxSeconds);
    if (elapsed >= this.maxSeconds) {
      this.stopRecording();
    }
  }

  async _onRecorderStop(format) {
    const durationSeconds = Math.min(
      (performance.now() - this._startedAt) / 1000,
      this.maxSeconds
    );
    const chunks = this._chunks;
    const discard = this._discardOnStop || this._destroyed;
    const extra = this._endTake(discard);
    this._teardownCapture();
    if (discard) {
      return;
    }

    const blob = new Blob(chunks, { type: format.mimeType.split(";")[0] });
    if (!blob.size) {
      this.phase = PHASE_IDLE;
      this.errorMessage = i18n(
        "npn_critique_reply.modal.voice_note.error_empty"
      );
      this._endWait(false);
      return;
    }
    await this._upload({ blob, format, durationSeconds, extra });
  }

  // Hands the take to the parent, or keeps it until the critic tries again or
  // removes it.
  async _upload(take) {
    const number = ++this._take;
    this.errorMessage = null;
    this.phase = PHASE_UPLOADING;
    let upload;
    let error;
    try {
      upload = await uploadVisualNotesBlob(
        take.blob,
        voiceNoteFilename(this.args.topicId, take.format.extension)
      );
    } catch (e) {
      error = e;
    }
    if (this._destroyed || number !== this._take) {
      return;
    }

    if (upload) {
      this._letGo();
      this.args.onChange?.({
        ...take.extra,
        uploadId: upload.id ?? null,
        url: upload.url ?? null,
        shortUrl: upload.short_url ?? null,
        durationSeconds: Math.round(take.durationSeconds),
      });
    } else {
      this._keptTake ??= { ...take, url: URL.createObjectURL(take.blob) };
      this.errorMessage = i18n(
        "npn_critique_reply.modal.voice_note.error_upload",
        // Without an answer from the forum there is nothing to add.
        { detail: error?.jqXHR?.status ? extractError(error) : "" }
      ).trim();
    }
    this.phase = PHASE_IDLE;
    this._endWait(!!upload);
  }

  // Tell the parent the take is over, exactly once per take, and
  // collect whatever it wants attached to the note.
  _endTake(discarded) {
    if (!this._takeOpen) {
      return null;
    }
    this._takeOpen = false;
    try {
      return this.args.onRecordingStop?.({ discarded }) ?? null;
    } catch {
      return null;
    }
  }

  // Release the microphone (so the browser's recording indicator goes
  // away) and stop the timer. Safe to call repeatedly.
  _teardownCapture() {
    this._endTake(true);
    if (this._timer) {
      clearInterval(this._timer);
      this._timer = null;
    }
    if (this._recorder && this._recorder.state !== "inactive") {
      try {
        this._recorder.stop();
      } catch {
        // Already stopping.
      }
    }
    this._recorder = null;
    this._stream?.getTracks().forEach((track) => track.stop());
    this._stream = null;
    this._chunks = [];
  }

  _captureErrorMessage(error) {
    const key =
      {
        NotAllowedError: "error_permission",
        SecurityError: "error_permission",
        NotFoundError: "error_no_microphone",
        OverconstrainedError: "error_no_microphone",
      }[error?.name] ?? "error_generic";
    return i18n(`npn_critique_reply.modal.voice_note.${key}`);
  }

  <template>
    <section
      class={{dConcatClass
        "npn-critique-voice-recorder"
        (if this.isOpen "npn-critique-voice-recorder--open")
      }}
      aria-label={{i18n "npn_critique_reply.modal.voice_note.heading"}}
      tabindex="-1"
      {{didInsert this.registerElement}}
      {{on "focusin" this.onFocusIn}}
      {{on "keydown" this.onKeyDown capture=true}}
      ...attributes
    >
      <span class="sr-only" role="status">{{this.announcement}}</span>

      {{#if this.showRecordButton}}
        <DButton
          class="btn-default btn-small npn-critique-voice-recorder__record"
          @icon="microphone"
          @label="npn_critique_reply.modal.voice_note.record"
          @title="npn_critique_reply.modal.voice_note.helper"
          @action={{this.startRecording}}
          @disabled={{@disabled}}
        />
      {{/if}}

      {{#if this.isRecording}}
        <span class="npn-critique-voice-recorder__live">
          <span
            class="npn-critique-voice-recorder__dot"
            aria-hidden="true"
          ></span>
          {{this.recordingLabel}}
        </span>
        <DButton
          class="btn-danger btn-small npn-critique-voice-recorder__stop"
          @icon="stop"
          @label="npn_critique_reply.modal.voice_note.stop"
          @action={{this.stopRecording}}
        />
        {{#if @capturesPointer}}
          <p class="npn-critique-voice-recorder__status">
            {{i18n "npn_critique_reply.modal.voice_note.pointer_hint"}}
          </p>
        {{/if}}
      {{/if}}

      {{#if this.isUploading}}
        <p class="npn-critique-voice-recorder__status">
          {{i18n "npn_critique_reply.modal.voice_note.uploading"}}
        </p>
      {{/if}}

      {{#if this.showKeptTake}}
        <audio
          class="npn-critique-voice-recorder__player"
          controls
          preload="metadata"
          src={{this._keptTake.url}}
        ></audio>
        <DButton
          class="btn-default btn-small npn-critique-voice-recorder__retry"
          @icon="arrow-rotate-right"
          @label="npn_critique_reply.modal.voice_note.retry"
          @action={{this.retryUpload}}
          @disabled={{@disabled}}
        />
        <DButton
          class="btn-flat btn-small npn-critique-voice-recorder__remove"
          @icon="trash-can"
          @label="npn_critique_reply.modal.voice_note.remove"
          @action={{this.removeKeptTake}}
          @disabled={{@disabled}}
        />
      {{/if}}

      {{#if this.hasNote}}
        {{#if this.playbackUrl}}
          <audio
            class="npn-critique-voice-recorder__player"
            controls
            preload="metadata"
            src={{this.playbackUrl}}
          ></audio>
        {{/if}}
        <DButton
          class="btn-flat btn-small npn-critique-voice-recorder__rerecord"
          @icon="microphone"
          @label="npn_critique_reply.modal.voice_note.rerecord"
          @action={{this.startRecording}}
          @disabled={{@disabled}}
        />
        <DButton
          class="btn-flat btn-small npn-critique-voice-recorder__remove"
          @icon="trash-can"
          @label="npn_critique_reply.modal.voice_note.remove"
          @action={{this.removeNote}}
          @disabled={{@disabled}}
        />
      {{/if}}

      {{#if this.isRequesting}}
        <p class="npn-critique-voice-recorder__status">
          {{i18n "npn_critique_reply.modal.voice_note.requesting"}}
          {{i18n "npn_critique_reply.modal.voice_note.helper"}}
        </p>
      {{/if}}

      {{#if this.errorMessage}}
        <p class="npn-critique-voice-recorder__error" role="alert">
          {{this.errorMessage}}
        </p>
      {{/if}}
    </section>
  </template>
}
