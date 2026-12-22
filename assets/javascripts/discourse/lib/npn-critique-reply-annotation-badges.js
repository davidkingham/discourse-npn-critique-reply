// Cooked-post decorator that turns plain-text annotation references
// like [1], [A1], [S1], [D1], [R1], [E1] into small styled inline
// badges that visually match the annotations on the post's visual-
// notes image.
//
// Raw post text stays untouched — the user composes plain markers in
// the modal textarea, the server stores plain markdown, the cooked
// HTML is generated normally by Discourse. THIS decorator runs after
// cooking and rewrites text nodes in-place.
//
// Source of truth for "which labels are styled" is the post's
// `npn_visual_notes.annotations` payload. References that aren't
// present in the payload — `[A99]` typo, manual hand-edit, etc. —
// stay as plain text. Markers inside <code>, <pre>, and <a> are
// skipped so prose context (e.g. an inline code snippet that happens
// to contain `[1]`) doesn't get badged.
//
// A badge whose annotation is drawn on a marked-up image in the same post
// opens that image when pressed. Every other badge is only a label.
//
// The decorator is intentionally idempotent: Discourse regenerates
// the cooked HTML on update, so we always start from fresh markup
// rather than detecting existing badges and skipping them.

import lightbox from "discourse/lib/lightbox";
import { i18n } from "discourse-i18n";
import { annotationLabels } from "./npn-critique-reply-voice-note";

// Annotation kind → CSS modifier class suffix. The mapping is small
// and explicit so the SCSS file stays in lock-step.
const KIND_CSS_SUFFIX = Object.freeze({
  pin: "note",
  crop: "crop",
  eye_path: "eye-path",
  // area_note is the canonical post-unification kind; reuses the
  // existing "attention" badge style so new [A1] markers render
  // visually identical to legacy attention_pull markers.
  area_note: "attention",
  attention_pull: "attention",
  strong_area: "strong-area",
  direction_arrow: "direction",
  relationship_arrow: "relationship",
});

// Build the label-to-CSS-suffix map for a single post's annotations.
// Pins use their numeric `number` field ("1", "2", …); every other
// kind uses the alpha-prefixed `label` field ("A1", "S2", "E1", …).
// Returns a Map so callers get O(1) lookups during text-node walks.
export function buildAnnotationLabelMap(annotations) {
  const map = new Map();
  if (!Array.isArray(annotations)) {
    return map;
  }
  for (const annotation of annotations) {
    if (!annotation || typeof annotation !== "object") {
      continue;
    }
    const suffix = KIND_CSS_SUFFIX[annotation.kind];
    if (!suffix) {
      continue;
    }
    if (annotation.kind === "pin") {
      const number = annotation.number;
      if (typeof number === "number" && Number.isInteger(number) && number >= 1) {
        map.set(String(number), suffix);
      }
      continue;
    }
    if (annotation.kind === "crop") {
      // Multi-image critiques may carry numbered crop labels ("Crop
      // 1", "Crop 2", …) — register the annotation's own label when
      // present so its token gets styled. Always register the
      // legacy "Crop" / "CROP" forms too so single-crop posts and
      // posts written before this change keep their badge.
      const label = annotation.label;
      if (typeof label === "string" && label.length > 0) {
        map.set(label, suffix);
      }
      map.set("Crop", suffix);
      map.set("CROP", suffix);
      continue;
    }
    const label = annotation.label;
    if (typeof label === "string" && label.length > 0) {
      map.set(label, suffix);
    }
  }
  return map;
}

// Label → the lightbox link of the marked-up image that shows it. A label
// is left out when its annotation isn't in the payload, or when the post
// has no such image, or shows it at full size already (no lightbox link).
function buildAnnotationLinkMap(cookedElement, payload) {
  const links = new Map();
  const sources = Array.isArray(payload.sources) ? payload.sources : [];
  for (const annotation of payload.annotations) {
    const index = annotation?.image_index ?? 0;
    const output = sources.length
      ? sources.find((source) => source?.image_index === index)?.visual_output
      : payload.visual_output;
    const base62 = /^upload:\/\/([a-zA-Z0-9]+)/.exec(output?.short_url)?.[1];
    const link =
      base62 &&
      cookedElement
        .querySelector(`a.lightbox img[data-base62-sha1="${base62}"]`)
        ?.closest("a.lightbox");
    if (!link) {
      continue;
    }
    for (const label of annotationLabels(annotation)) {
      if (!links.has(label)) {
        links.set(label, link);
      }
    }
  }
  return links;
}

// Pressing the badge opens the marked-up image it refers to, the same way
// pressing the image does.
function openImageOnPress(badge, link, cookedElement) {
  const label = badge.getAttribute("data-label");
  badge.classList.add("npn-annotation-badge--open");
  badge.setAttribute("role", "button");
  badge.setAttribute("tabindex", "0");
  badge.setAttribute(
    "title",
    i18n("npn_critique_reply.annotation_badge.open", { label })
  );

  const open = async (event) => {
    // The voice walkthrough takes over badges that have a moment in the
    // recording (npn-critique-reply-voice-walkthrough.js).
    if (badge.classList.contains("npn-annotation-badge--jump")) {
      return;
    }
    event.preventDefault();
    // Core sets this up for every post. Waiting for it means an early
    // press can't follow the link to the image file instead.
    await lightbox(cookedElement);
    link.click();
  };
  badge.addEventListener("click", open);
  badge.addEventListener("keydown", (event) => {
    if (event.key === "Enter" || event.key === " ") {
      open(event);
    }
  });
}

// Maps an annotation-reference label to its badge CSS-suffix variant
// (`.npn-annotation-badge--{suffix}`) purely from the label family —
// numeric → pins; `Crop` / `CROP` / `Crop N` → crop; A/S/D/R/E prefixes →
// the other kinds. Mirrors `KIND_CSS_SUFFIX` (kind → suffix) but works
// from the marker text alone, with no annotation payload. Shared by the
// modal's cooked-Preview re-badging and the rich-editor pill decoration so
// all three surfaces (post, preview, editor) stay in lock-step. Returns
// `null` for anything that isn't a recognized label family.
export function annotationLabelToBadgeSuffix(label) {
  if (typeof label !== "string" || label.length === 0) {
    return null;
  }
  if (/^\d/.test(label)) {
    return "note";
  }
  if (label === "Crop" || label === "CROP" || /^Crop \d/.test(label)) {
    return "crop";
  }
  switch (label[0]) {
    case "A":
      return "attention";
    case "S":
      return "strong-area";
    case "D":
      return "direction";
    case "R":
      return "relationship";
    case "E":
      return "eye-path";
    default:
      return null;
  }
}

// Tags whose descendants should NEVER be badged. Code blocks and
// links carry their own visual meaning, and rewriting their text
// would corrupt the surrounding markup (e.g. an `<a href>` text
// containing `[1]` shouldn't suddenly grow a <span> child).
const SKIP_ANCESTOR_TAGS = new Set([
  "CODE",
  "PRE",
  "A",
  "TEXTAREA",
  "INPUT",
  "SCRIPT",
  "STYLE",
]);

// Single pattern covering every valid token shape — the label-map
// gate after-the-fact filters out anything that's not in this
// post's annotations. Numeric form for pins, alpha+number for the
// other labelled kinds. `Crop` is the canonical form, `CROP` is
// the legacy form (kept so old posts still render badges).
// Multi-image critiques may have 2+ crops; once that happens the
// modal stamps each one with a "Crop N" label (Crop 1, Crop 2, …)
// and the textarea token shifts accordingly. Single-crop critiques
// stay as the legacy "[Crop]" / "[CROP]" forms. The pattern below
// accepts all three so old posts and new posts both render badges.
export const TOKEN_PATTERN =
  /\[([1-9]\d{0,2}|Crop \d{1,2}|Crop|CROP|[ASDRE]\d{1,3})\]/g;

// Walk every text node under `root` whose ancestors don't include a
// skip-tag, and hand each one to `replaceTokensInTextNode`. We
// collect the nodes first because mutating the DOM during a live
// TreeWalker iteration can confuse the walker.
function collectEligibleTextNodes(root) {
  const out = [];
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
    acceptNode(node) {
      if (!node.nodeValue || node.nodeValue.indexOf("[") === -1) {
        return NodeFilter.FILTER_REJECT;
      }
      let p = node.parentElement;
      while (p && p !== root) {
        if (SKIP_ANCESTOR_TAGS.has(p.tagName)) {
          return NodeFilter.FILTER_REJECT;
        }
        p = p.parentElement;
      }
      return NodeFilter.FILTER_ACCEPT;
    },
  });
  while (walker.nextNode()) {
    out.push(walker.currentNode);
  }
  return out;
}

// Rewrite a single text node, replacing valid annotation references
// with badge <span>s and leaving everything else untouched. Returns
// silently when there's nothing to replace. `resolveSuffix(label)`
// returns the CSS-suffix for a token, or a falsy value to leave it as
// plain text — the posted-critique path resolves via the annotations
// labelMap, the modal Preview resolves by label pattern.
function replaceTokensInTextNode(textNode, resolveSuffix) {
  const text = textNode.nodeValue;
  // Reset the global regex's lastIndex each call — String#matchAll
  // creates a fresh iterator so this is defensive against future
  // refactors.
  TOKEN_PATTERN.lastIndex = 0;
  const matches = [];
  for (const match of text.matchAll(TOKEN_PATTERN)) {
    if (resolveSuffix(match[1])) {
      matches.push(match);
    }
  }
  if (matches.length === 0) {
    return;
  }

  const fragment = document.createDocumentFragment();
  let cursor = 0;
  for (const match of matches) {
    const label = match[1];
    const suffix = resolveSuffix(label);
    if (match.index > cursor) {
      fragment.appendChild(
        document.createTextNode(text.slice(cursor, match.index))
      );
    }
    const span = document.createElement("span");
    span.className = `npn-annotation-badge npn-annotation-badge--${suffix}`;
    // Visible badge text omits the brackets — the styled pill IS the
    // visual reference. The data-label attribute keeps the original
    // token addressable: it is how a badge finds the image to open and
    // the voice walkthrough finds its moment.
    span.textContent = label;
    span.setAttribute("data-label", label);
    fragment.appendChild(span);
    cursor = match.index + match[0].length;
  }
  if (cursor < text.length) {
    fragment.appendChild(document.createTextNode(text.slice(cursor)));
  }
  textNode.parentNode.replaceChild(fragment, textNode);
}

// Entry point invoked by the api.decorateCookedElement registration
// in the api-initializer. Cheap no-op for posts that don't carry an
// npn_visual_notes payload — the gate is checked once at the top so
// the TreeWalker only runs for the small subset of posts that
// actually need it.
export function decorateCriticueReplyAnnotations(cookedElement, helper) {
  const post = helper?.model;
  if (!post) {
    return;
  }
  const payload = post.npn_visual_notes;
  if (!payload || !Array.isArray(payload.annotations)) {
    return;
  }
  const labelMap = buildAnnotationLabelMap(payload.annotations);
  if (labelMap.size === 0) {
    return;
  }
  // Resolve by the post's own annotation payload first (authoritative —
  // a crop's "Crop 2" label, a pin's number, etc. map to the exact
  // kind that was saved). Fall back to the label FAMILY for any
  // well-formed token the payload doesn't explicitly carry.
  //
  // Why the fallback matters: in a multi-image critique, labels are
  // assigned GLOBALLY across images (A1, A2, …) but the cooked body
  // groups text per image. A reference like `[A2]` can therefore sit in
  // one image's notes while its area annotation rides under a different
  // image_index — or the annotation may have been removed, leaving the
  // reference behind. In all those cases the token is still a deliberate
  // A/S/D/R/E/Crop/pin reference the critic typed, and the editor +
  // live Preview already render it as a pill via the same family
  // resolver. Without this fallback the FINAL post was the only surface
  // that left `[A2]` as bare text — the bug this fixes. Tokens that
  // aren't a recognized family (a stray `[A99]`-style typo) still
  // resolve to null and stay plain.
  decorateAnnotationTokens(
    cookedElement,
    (label) => labelMap.get(label) ?? annotationLabelToBadgeSuffix(label)
  );

  const links = buildAnnotationLinkMap(cookedElement, payload);
  for (const badge of cookedElement.querySelectorAll(
    ".npn-annotation-badge[data-label]"
  )) {
    const link = links.get(badge.getAttribute("data-label"));
    if (link) {
      openImageOnPress(badge, link, cookedElement);
    }
  }
}

// Reusable: decorate an arbitrary element's annotation-reference tokens
// into badge spans, given a `resolveSuffix(label) -> suffix|falsy`
// function. Shares the TreeWalker + skip-ancestor rules with the posted-
// critique decorator above, so the modal Preview (which cooks the draft
// text and resolves variants by label pattern) stays in lockstep with how
// the final post renders.
export function decorateAnnotationTokens(element, resolveSuffix) {
  if (!element || typeof resolveSuffix !== "function") {
    return;
  }
  const nodes = collectEligibleTextNodes(element);
  for (const node of nodes) {
    replaceTokensInTextNode(node, resolveSuffix);
  }
}
