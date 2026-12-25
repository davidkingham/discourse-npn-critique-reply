import { service } from "@ember/service";
import { cacheShortUploadUrl } from "pretty-text/upload-short-url";
import escapeRegExp from "discourse/lib/escape-regexp";
import { displayErrorForUpload } from "discourse/lib/uploads";
import UppyComposerUpload from "discourse/lib/uppy/composer-upload";
import UppyMediaOptimization from "discourse/lib/uppy-media-optimization-plugin";
import { i18n } from "discourse-i18n";
import { whenSilent } from "./npn-critique-reply-silence";

const EVENTS = "npn-critique-reply";

// What Discourse's plain box shows while a file is on its way, such as
// "[Uploading: reeds.jpg…]()". A second file with that name gets a "(1)", which
// is in its label. The rich editor puts a backslash before some characters.
function placeholderPattern(file, label) {
  const inText = (name) =>
    [...name].map((char) => `\\\\?${escapeRegExp(char)}`).join("");
  const line = (key, name) =>
    i18n(key, { filename: "\n" }).split("\n").map(escapeRegExp).join(name);
  const uploading = label ? inText(label) : ".*?";
  const processing = file ? inText(file.name) : ".*?";
  return new RegExp(
    `\\[(?:${line("uploading_filename", uploading)}|` +
      `${line("processing_filename", processing)})\\]\\(\\)`,
    "g"
  );
}

// The rich editor's own words for a picture that failed.
const UPLOAD_FAILED = "[Upload failed]";

// All that the rich editor's text has of a picture that it is still reading. It
// writes backslashes into words like these of the critic's own.
const UNREAD = /\[image\](?!\()/g;

function picturePattern(address) {
  const title = '"(?:\\\\"|[^"])*"';
  return new RegExp(
    `!\\[(?:\\\\.|\\[[^\\[\\]]*\\]|[^\\[\\]\\\\])*\\]` +
      `\\(${escapeRegExp(address)}(?: ${title})?\\)`,
    "g"
  );
}

/**
 * Discourse's own uploader, the one behind the normal reply box, for the
 * writing box of the workspace. It takes what is pasted or dropped there, shows
 * it while it uploads, and says why when a file can't be uploaded.
 *
 * The workspace has more than one text, and can show another one, or another
 * kind of box, while a file is on its way. So this remembers which text a file
 * was added to, and puts it there.
 */
export default class WorkspaceUploads extends UppyComposerUpload {
  @service mediaOptimizationWorker;

  uppyId = "npn-critique-reply-uppy";
  editorInputClass = ".d-editor-input, .npn-critique-reply-modal__textarea";

  // Discourse looks for the upload button of the normal reply box, which may be
  // open behind the workspace. The workspace has no such button.
  mobileFileUploaderId = "npn-critique-reply-no-upload-button";

  // Discourse reports to the normal reply box here, and that may have an upload
  // of its own.
  composer = {
    set: () => {},
    setProperties: ({ isUploading }) => this.#settle(isUploading === false),
  };

  textManipulation = {
    placeholder: {
      insert: (file) => this.#insert(file),
      progress: (file) => this.#boxOf(file)?.placeholder.progress(file),
      progressComplete: (file) =>
        this.#boxOf(file)?.placeholder.progressComplete(file),
      success: (file, markdown) => this.#replace(file, markdown),
      cancel: (file) => this.#replace(file, ""),
      cancelAll: () => {
        for (const { file } of [...this.#added.values()]) {
          this.#replace(file, "");
        }
      },
    },
    autoGridImages: (names) => this.box?.autoGridImages(names),
  };

  // Discourse's TextManipulation of the writing box on screen.
  box = null;

  #texts;
  #added = new Map();
  // The pictures out of pasted pages by name. Each has an address of its own in
  // the text while it uploads. Its upload is null when it failed.
  #pictures = new Map();
  #hasUnread = false;
  #reading = 0;
  #waiting = [];
  #hasFailed = false;

  // As in Discourse's own reply boxes, for a forum that shrinks photographs
  // before they are sent.
  #mediaOptimization = {
    pluginClass: UppyMediaOptimization,
    optionsResolverFn: ({ isMobileDevice }) => ({
      optimizeFn: (file, options) =>
        this.mediaOptimizationWorker.optimizeImage(file, options),
      cancelFn: (id) => this.mediaOptimizationWorker.cancel(id),
      runParallel: !isMobileDevice,
    }),
  };

  /**
   * @param {object} workspace This is torn down with it.
   * @param {() => { value: string, isOnScreen: boolean }[]} texts Gives all texts
   *   of the critique. Each can be read and changed also when it isn't on screen.
   */
  constructor(workspace, texts) {
    super(workspace, {
      composerEventPrefix: EVENTS,
      composerModel: { privateMessage: false },
      uploadMarkdownResolvers: [],
      uploadPreProcessors: [],
      uploadHandlers: [],
      fileUploadElementId: "npn-critique-reply-upload-input",
    });
    this.#texts = texts;
    if (this.siteSettings.composer_media_optimization_image_enabled) {
      this.uploadPreProcessors.push(this.#mediaOptimization);
    }
  }

  get isUploading() {
    return this.#isBusy || this.#unreadTexts.length > 0;
  }

  get #isBusy() {
    return (
      this.#reading > 0 || !!this.uppyWrapper.uppyInstance?.getFiles().length
    );
  }

  get #onTheirWay() {
    return [...this.#pictures.values()].filter(
      ({ upload }) => upload === undefined
    );
  }

  // Whether the rich editor on screen has pictures that it is still reading.
  get #isReadingPage() {
    let isReading = false;
    this.box?.view?.state.doc.descendants(({ attrs }) => {
      isReading ||= !!attrs.src?.startsWith("data:");
    });
    return isReading;
  }

  get #unreadTexts() {
    return this.#hasUnread
      ? this.#texts().filter(({ value }) => value?.match(UNREAD))
      : [];
  }

  setup(element) {
    super.setup(element);
    // By itself Discourse waits for ever when the connection falls silent.
    this.uppyWrapper.uppyInstance.getPlugin("XHRUpload")?.setOptions({
      onBeforeRequest: (xhr, retryCount, files) =>
        whenSilent(xhr, () => this.#giveUp(files)),
    });
    this.appEvents.on("composer:cancel-upload", this, "cancelFromBox");
    this.appEvents.on("composer:add-files", this, "addFromPastedPage");
    this.appEvents.on(`${EVENTS}:upload-success`, this, "onArrived");
    this.appEvents.on(`${EVENTS}:upload-error`, this, "onFailed");
  }

  teardown() {
    if (this.uppyWrapper.uppyInstance) {
      this.appEvents.off("composer:cancel-upload", this, "cancelFromBox");
      this.appEvents.off("composer:add-files", this, "addFromPastedPage");
      this.appEvents.off(`${EVENTS}:upload-success`, this, "onArrived");
      this.appEvents.off(`${EVENTS}:upload-error`, this, "onFailed");
      this.#pictures.clear();
    }
    super.teardown();
  }

  // Resolves once nothing is on its way any more, to whether all of it arrived.
  // Discourse has told the critic why when something didn't.
  finish() {
    return new Promise((resolve) => {
      this.#waiting.push(resolve);
      this.#hasFailed ||= this.giveUpUnread();
      this.#settle();
    });
  }

  cancelAll() {
    if (this.isUploading) {
      this._cancelUpload();
    }
  }

  // The text without what stands for a file that isn't there yet.
  withoutPlaceholders(text) {
    if (!this.isUploading || !text) {
      return text;
    }
    const rest = this.#onTheirWay.reduce(
      (kept, { address }) => kept.replace(picturePattern(address), ""),
      text.replace(placeholderPattern(), "")
    );
    return this.#hasUnread ? rest.replace(UNREAD, "") : rest;
  }

  // The × on a photograph that uploads, or the photograph was deleted.
  cancelFromBox(upload) {
    if (upload) {
      this._cancelUpload(upload);
    }
  }

  // Call this with each change that the rich editor makes to a text.
  onRichText(text) {
    if (text.includes("](blob:")) {
      this.addFromRichEditor();
    }
    if (text.includes("](upload://image-")) {
      this.putPictures();
    }
    this.#hasUnread = !!text.match(UNREAD) && this.#isReadingPage;
  }

  // Call this before another text takes the place of the one on screen. A picture
  // that the rich editor hasn't read by then never arrives, and nobody could tell
  // which one belongs to these words.
  giveUpUnread() {
    const texts = this.#unreadTexts;
    for (const text of texts) {
      text.value = text.value.replace(UNREAD, UPLOAD_FAILED);
    }
    if (texts.length) {
      displayErrorForUpload({}, this.siteSettings, "image");
    }
    return texts.length > 0;
  }

  // The rich editor sends the pictures of a pasted page to the normal reply box
  // to be uploaded. When nothing takes them, it writes "image" in their place.
  async addFromPastedPage(files, options) {
    if (!options?.skipPlaceholder) {
      return;
    }
    const held = [files].flat().filter((file) => this.#holdPlace(file));
    if (!held.length) {
      return;
    }
    this.#reading += 1;
    try {
      await this._addFiles(held, options);
    } catch {
      displayErrorForUpload({}, this.siteSettings, "image");
    } finally {
      this.#reading -= 1;
      this.#settle();
    }
  }

  // Safari's engine can put a pasted picture into the rich editor by itself,
  // without giving the page a file. Nobody else can open the address it has
  // then, so it is taken out again and uploaded like the others.
  async addFromRichEditor() {
    // The editor is in the middle of a change.
    await Promise.resolve();
    const view = this.box?.view;
    const pictures = [];
    view?.state.doc.descendants(({ attrs, nodeSize }, pos) => {
      if (
        attrs.src?.startsWith("blob:") &&
        !attrs.placeholder &&
        !attrs.originalSrc
      ) {
        pictures.unshift({ src: attrs.src, from: pos, to: pos + nodeSize });
      }
    });
    if (!pictures.length) {
      return;
    }
    const change = view.state.tr;
    pictures.forEach(({ from, to }) => change.delete(from, to));
    view.dispatch(change);

    this.#reading += 1;
    try {
      const blobs = await Promise.all(
        pictures.reverse().map(async ({ src }) => (await fetch(src)).blob())
      );
      const files = blobs.map((blob) => {
        const name = `image.${blob.type.split("/")[1]}`;
        return new File([blob], name, { type: blob.type });
      });
      await this._addFiles(files, { pasted: true });
    } catch {
      this.#hasFailed = true;
      displayErrorForUpload({}, this.siteSettings, "image");
    } finally {
      this.#reading -= 1;
      this.#settle();
    }
  }

  onArrived(name, upload) {
    this.#endPicture(name, upload);
  }

  onFailed({ name }) {
    this.#hasFailed = true;
    this.#endPicture(name, null);
  }

  // Puts what became of a picture wherever its address is. Undo can bring that
  // back later, so this is also called when an address is in the text again.
  putPictures() {
    for (const { address, upload } of this.#pictures.values()) {
      if (upload === undefined) {
        continue;
      }
      this.#putOnScreen(address, upload);
      for (const text of this.#texts()) {
        if (text.value?.includes(address)) {
          text.value = upload
            ? text.value.replaceAll(address, upload.short_url)
            : text.value.replace(picturePattern(address), UPLOAD_FAILED);
        }
      }
    }
  }

  #giveUp(files) {
    const uppy = this.uppyWrapper.uppyInstance;
    for (const file of files) {
      if (uppy?.getFile(file.id)) {
        this._handleUploadError(file, new Error("No answer"));
        // Its request ends with it.
        uppy.removeFile(file.id);
      }
    }
  }

  // The rich editor forgets which picture belongs where when another text comes
  // on screen, and after 30 seconds. So it gets an answer right away, with an
  // address that stays in the text until the picture is there.
  #holdPlace(file) {
    // The critic may have left its text or deleted it.
    if (!this.#isReadingPage) {
      return false;
    }
    const { view } = this.box;
    const url = URL.createObjectURL(file);
    // No upload has a hyphen in its address.
    const address = `upload://image-${url.split("/").pop()}`;
    const preview = { url, short_url: address };
    cacheShortUploadUrl(address, preview);
    this.#pictures.set(file.name, { address });
    const { dispatch } = view;
    view.dispatch = (change) => dispatch(this.#withoutUndo(change));
    try {
      this.appEvents.trigger("composer:upload-success", file.name, preview);
    } finally {
      view.dispatch = dispatch;
    }
    return true;
  }

  #endPicture(name, upload) {
    const picture = this.#pictures.get(name);
    if (picture) {
      picture.upload = upload;
      this.putPictures();
    }
  }

  // Undo would bring back the picture as the page had it, and then it would
  // upload again. The editor keeps a change to itself that isn't for undo, but
  // not one that follows from it.
  #withoutUndo(change) {
    const quiet = this.box.view.state.tr.setMeta("addToHistory", false);
    return change.setMeta("appendedTransaction", quiet);
  }

  // The rich editor would lose the critic's cursor if only the text changed.
  #putOnScreen(address, upload) {
    const view = this.box?.view;
    if (!view) {
      return;
    }
    const { doc, schema, tr: change } = view.state;
    doc.descendants(({ attrs, nodeSize }, pos) => {
      if (attrs.originalSrc !== address) {
        return;
      }
      const start = change.mapping.map(pos);
      if (upload) {
        const { url: src, short_url: originalSrc } = upload;
        change.setNodeMarkup(start, null, { ...attrs, src, originalSrc });
      } else {
        const words = schema.text(UPLOAD_FAILED);
        change.replaceWith(start, start + nodeSize, words);
      }
    });
    if (change.docChanged) {
      view.dispatch(this.#withoutUndo(change));
    }
  }

  #settle(hasEnded = true) {
    if (this.#isBusy || !hasEnded) {
      return;
    }
    // Discourse gives up all of them when there are too many at once.
    for (const { file } of [...this.#added.values()]) {
      this.#hasFailed = true;
      this.#replace(file, "");
    }
    for (const picture of this.#onTheirWay) {
      this.#hasFailed = true;
      picture.upload = null;
    }
    this.putPictures();
    const hasArrived = !this.#hasFailed;
    this.#hasFailed = false;
    this.#waiting.splice(0).forEach((resolve) => resolve(hasArrived));
  }

  #insert(file) {
    const box = this.box;
    const labels = [...this.#added.values()].map(({ label }) => label);
    const names = [file.name];
    while (labels.includes(names[0])) {
      names.unshift(`${file.name}(${names.length})`);
    }
    const [label, previous] = names;
    const text = this.#texts().find(({ isOnScreen }) => isOnScreen);
    this.#added.set(file.id, { file, box, text, label });

    if (box && "textarea" in box) {
      // The plain box takes the number for a second file of that name from the
      // text of the normal reply box. Here it gets the last one in use.
      const reply = previous
        ? `[${i18n("uploading_filename", { filename: previous })}]()`
        : "";
      Object.defineProperty(box.placeholder, "composer", {
        value: { model: { reply } },
        configurable: true,
      });
    }
    box?.placeholder.insert(file);
  }

  // The box where this file's placeholder is, if it is still on screen.
  #boxOf(file) {
    const added = this.#added.get(file.id);
    return added?.box === this.box && added?.text.isOnScreen ? this.box : null;
  }

  // Puts the file where its placeholder is, or, when that got lost on the way to
  // another box, at the end of its text. Without markdown it takes the
  // placeholder away.
  #replace(file, markdown) {
    const added = this.#added.get(file.id);
    if (!added) {
      return;
    }
    this.#added.delete(file.id);
    const { box, text, label } = added;
    const placeholder = placeholderPattern(file, label);
    const isShown = box && box === this.box && text.isOnScreen;

    if (isShown) {
      if ("textarea" in box && !text.value?.match(placeholder)) {
        // The critic has deleted it.
        return;
      }
      if (markdown) {
        box.placeholder.success(file, markdown);
      } else {
        box.placeholder.cancel(file);
      }
    }

    // The name comes first, and may have brackets of its own.
    const address = markdown.match(/\]\(([^\s)]+)/)?.[1];
    const hasArrived = address && text.value.includes(address);
    if (hasArrived && isShown) {
      return;
    }
    if (text.value.match(placeholder)) {
      let isFirst = true;
      text.value = text.value.replace(placeholder, (match) => {
        const replacement = isFirst ? markdown : match;
        isFirst = false;
        return replacement;
      });
    } else if (markdown && !hasArrived) {
      text.value = [text.value.trimEnd(), markdown].filter(Boolean).join("\n\n");
    }
  }
}
