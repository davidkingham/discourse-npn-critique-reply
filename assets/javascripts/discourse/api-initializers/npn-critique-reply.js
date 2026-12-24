import { apiInitializer } from "discourse/lib/api";
import { buildQuote } from "discourse/lib/quote";
import Composer from "discourse/models/composer";
import Draft from "discourse/models/draft";
import { i18n } from "discourse-i18n";
import NpnCritiqueReplyModal from "../components/modal/npn-critique-reply-modal.gjs";
import NpnCombineRepliesMessage from "../components/npn-combine-replies-message.gjs";
import {
  canOpenWorkspaceFromComposer,
  moveReplyToWorkspace,
} from "../components/npn-composer-open-workspace.gjs";
import NpnComposerRequestHint from "../components/npn-composer-request-hint.gjs";
import NpnCritiqueDock from "../components/npn-critique-dock.gjs";
import NpnCritiqueReplyFooterButtons from "../components/npn-critique-reply-footer-buttons.gjs";
import NpnCritiqueReplyInvitationPanel from "../components/npn-critique-reply-invitation-panel.gjs";
import NpnEditVisualCritiqueButton from "../components/npn-edit-visual-critique-button.gjs";
import NpnMentionLayoutMessage from "../components/npn-mention-layout-message.gjs";
import NpnReplyToNameButton from "../components/npn-reply-to-name-button.gjs";
import NpnUnfinishedCritiquesLine from "../components/npn-unfinished-critiques-line.gjs";
import NpnUnfinishedCritiquesList from "../components/npn-unfinished-critiques-list.gjs";
import { decorateCriticueReplyAnnotations } from "../lib/npn-critique-reply-annotation-badges.js";
import annotationPillExtension from "../lib/npn-critique-reply-annotation-pill-extension.js";
import {
  isCritiqueEligible,
  isOwnPhotograph,
} from "../lib/npn-critique-reply-eligibility.js";
import { markAnswered } from "../lib/npn-critique-reply-unanswered.js";
import { decorateVoiceWalkthrough } from "../lib/npn-critique-reply-voice-walkthrough.js";

// Wires up three things:
//
// 1. The topic footer's reply area, via the upgrade-safe
//    `topic-footer-main-buttons-before-create` plugin outlet. The
//    component shows ONE primary action chosen by who is looking (Start a
//    Critique for a first-time critic, "Reply to topic" or a per-category
//    label otherwise) and hides the native Reply button with CSS. With
//    `npn_critique_reply_footer_takeover` off it falls back to the old
//    standalone "Start a Critique" button beside the untouched native
//    Reply. See npn-critique-reply-footer-buttons.gjs.
//
// 2. A compact "Start a thoughtful critique" invitation panel rendered via
//    `api.renderAfterWrapperOutlet("post-article", …)` — `post-article` is
//    a WRAPPER outlet, so plain `renderInOutlet` would replace the
//    `<article>` element (and along with it the post content + every
//    reply in the stream). The wrapper-after API renders the connector
//    immediately after the article without disturbing the wrapped
//    content. The component then filters via `post.post_number === 1`
//    so the panel only renders below the OP. Gated separately via
//    `npn_critique_reply_show_below_op` so admins can dial each entry
//    point on/off independently of the footer button.
//
// 3. The "Edit Visual Critique" post-menu button, registered via
//    `api.registerValueTransformer("post-menu-buttons", …)`. This is
//    the documented Glimmer-friendly replacement for the now-
//    decommissioned `api.addPostMenuButton` hook (see
//    `discourse/app/lib/plugin-api.gjs` for the decommission notice
//    and `discourse/app/components/post/menu.gjs` for the
//    transformer call). The earlier widget-API attempt crashed app
//    boot — this transformer integrates with the new Glimmer post
//    component without touching widget internals. Visibility is
//    gated twice: once at the DAG level here (no entry added when
//    the post has no visual notes or the viewer can't edit), and
//    once via `shouldRender` inside the button component itself.
//
// 4. Inline annotation-badge decorator for cooked critique posts.
//    Walks the post's cooked DOM after Discourse renders the
//    markdown, finds plain text references like [1], [A1], [S1],
//    [D1], [R1], [E1] inside paragraphs/list items, and rewrites
//    them as small styled <span> badges that visually match the
//    annotations on the visual-notes image. Source of truth for
//    which labels are valid is the post's `npn_visual_notes`
//    payload; references not present in the payload stay as plain
//    text. Code/pre/anchor descendants are skipped so unrelated
//    `[1]`s in unrelated content are left alone. See
//    npn-critique-reply-annotation-badges.js for the walker.
//
// 5. A staff-only, debug-only console log of the serialized
//    `npn_critique_reply` metadata on each topic view. Pure verification
//    aid — no DOM, no UI. Gated on `npn_critique_reply_debug_enabled` AND
//    staff role.

export default apiInitializer((api) => {
  api.renderInOutlet(
    "topic-footer-main-buttons-before-create",
    NpnCritiqueReplyFooterButtons
  );
  api.renderAfterWrapperOutlet("post-article", NpnCritiqueReplyInvitationPanel);

  // Override the native Quote button (and the Ctrl+Q shortcut) so a quote
  // can flow into the Critique Workspace instead of the normal composer.
  // Core's topic controller `selectText()` fires `topic:quote-post`
  // ({ post, buffer, opts, handled }) BEFORE inserting into any composer;
  // setting `handled = true` short-circuits the native path. Both the
  // toolbar Quote button and Ctrl+Q route through `selectText()`, so this
  // single listener covers both. This replaces the old standalone
  // "Copy to Critique" toolbar button.
  //
  // Branching:
  //   1. Workspace OPEN on this topic → insert the quote into it.
  //   2. A normal reply composer already open → do nothing (native: the
  //      quote drops into that reply).
  //   3. Nothing open, critique-eligible topic → ask via a small dialog:
  //      "Start a Critique" (open the workspace pre-filled) or "Quote in a
  //      reply" (open the normal reply composer with the quote). The
  //      photographer, answering a critique, isn't asked to start one: the
  //      reply comes first for them, and the workspace goes by its name.
  //   4. Nothing open, non-eligible topic → native.
  const workspace = api.container.lookup("service:npn-critique-workspace");
  const quoteSettings = api.container.lookup("service:site-settings");
  const quoteCurrentUser = api.container.lookup("service:current-user");

  // Open the normal reply composer pre-filled with `markdown`, reproducing
  // core topic.js#selectText()'s composer-closed branch from the data we
  // already captured (post + built quote). We can't re-run selectText()
  // itself: by the time the user clicks a dialog button the selection is
  // gone and `quoteState.postId` is null (→ GET /posts/null). Merges into
  // an existing server draft just like core, so a quote doesn't clobber a
  // draft the critic already has for this topic.
  const openReplyWithQuote = async (post, markdown, topic) => {
    const composer = api.container.lookup("service:composer");
    const draftKey = post?.topic?.draft_key ?? topic?.draft_key;
    const opts = {
      action: Composer.REPLY,
      draftKey,
      draftSequence: post?.topic?.draft_sequence ?? topic?.draft_sequence,
    };
    if (post?.post_number === 1) {
      opts.topic = post?.topic ?? topic;
    } else {
      opts.post = post;
    }
    try {
      const draftData = draftKey ? await Draft.get(draftKey) : null;
      if (draftData?.draft) {
        const data = JSON.parse(draftData.draft);
        opts.draftSequence = draftData.draft_sequence;
        opts.reply = data.reply + "\n" + markdown;
      } else {
        opts.quote = markdown;
      }
    } catch {
      opts.quote = markdown;
    }
    composer.open(opts);
  };

  api.onAppEvent("topic:quote-post", (event) => {
    if (!event || event.handled) {
      return;
    }
    const markdown = buildQuote(event.post, event.buffer, event.opts);
    if (!markdown) {
      return;
    }
    const topicId = event.post?.topic_id;

    // (1) Open workspace on this topic.
    if (workspace?.insertQuote(markdown, topicId)) {
      event.handled = true;
      return;
    }

    // (2) A normal composer is already open / in draft → native behavior.
    const composer = api.container.lookup("service:composer");
    if (composer?.model) {
      return;
    }

    // (3) Nothing open: only intervene on critique-eligible topics.
    const topic =
      event.post?.topic ?? api.container.lookup("controller:topic")?.model;
    if (
      !isCritiqueEligible({
        topic,
        siteSettings: quoteSettings,
        currentUser: quoteCurrentUser,
      })
    ) {
      return;
    }

    event.handled = true;
    const own = isOwnPhotograph({ topic, currentUser: quoteCurrentUser });
    const dialog = api.container.lookup("service:dialog");
    const modal = api.container.lookup("service:modal");
    dialog.alert({
      title: i18n("npn_critique_reply.quote_choice.title"),
      message: i18n("npn_critique_reply.quote_choice.message"),
      buttons: [
        {
          label: i18n(
            own
              ? "npn_critique_reply.quote_choice.workspace"
              : "npn_critique_reply.quote_choice.start"
          ),
          class: own ? undefined : "btn-primary",
          action: () => {
            // Fire-and-forget: a block body (not an arrow expression) so
            // we DON'T return modal.show()'s promise. The dialog's button
            // handler `await`s the action before closing, and modal.show()
            // resolves only when the workspace closes — returning it would
            // leave this dialog open behind the workspace.
            modal.show(NpnCritiqueReplyModal, {
              model: {
                topic,
                metadata: topic?.npn_critique_reply ?? null,
                initialQuote: markdown,
              },
            });
          },
        },
        {
          label: i18n("npn_critique_reply.quote_choice.reply"),
          class: own ? "btn-primary" : undefined,
          action: () => {
            // Fire-and-forget (block body, no returned promise) so the
            // dialog closes immediately; the composer opens right after.
            openReplyWithQuote(event.post, markdown, topic);
          },
        },
      ],
    });
  });

  // Persistent "Critique in progress" dock for the minimize-to-dock flow.
  // `below-footer` is an application-level outlet (always rendered, every
  // route), so the single dock instance lives for the session and shows
  // itself only when a critique is minimized on the topic being viewed.
  api.renderInOutlet("below-footer", NpnCritiqueDock);

  // The way back to a critique that isn't finished, after the member left its
  // photograph: a line on Home, and a list on their own Drafts page.
  api.renderInOutlet("top-notices", NpnUnfinishedCritiquesLine);
  api.renderAfterWrapperOutlet(
    "user-activity-navigation-wrapper",
    NpnUnfinishedCritiquesList
  );

  // What the photographer asked for, at the top of the native composer —
  // so the request is in front of someone who hits Reply instead of
  // opening the Critique Workspace. The component gates itself (setting,
  // critique topic, reply to the topic/OP, not the author).
  api.renderInOutlet("before-composer-fields", NpnComposerRequestHint);

  // "Use critique tools" in the composer toolbar's options menu: moves
  // the reply being written into the workspace. Twin of the button in the
  // request strip above, which core covers with the editor on phones
  // while typing.
  api.addComposerToolbarPopupMenuOption({
    name: "npn-open-critique-workspace",
    icon: "far-pen-to-square",
    label: "npn_critique_reply.composer_workspace.button",
    condition: (composer) =>
      canOpenWorkspaceFromComposer({
        model: composer.model,
        siteSettings: quoteSettings,
        currentUser: quoteCurrentUser,
      }),
    action: () =>
      moveReplyToWorkspace(
        api.container.lookup("service:composer"),
        api.container.lookup("service:modal")
      ),
  });

  api.decorateCookedElement(decorateCriticueReplyAnnotations, {
    id: "npn-critique-reply-annotation-badges",
    onlyStream: true,
  });

  // Voice walkthrough (experimental): a critique reply's voice note
  // gets the image the critic was looking at, with their pointer
  // replayed over it in sync with the audio. No-op for every post
  // without an `npn_voice_note` pointer timeline.
  api.decorateCookedElement(decorateVoiceWalkthrough, {
    id: "npn-critique-reply-voice-walkthrough",
    onlyStream: true,
  });

  // Rich-editor (WYSIWYG) counterpart to the cooked-post badge decorator:
  // style the same [1]/[A1]/[Crop 2] marker tokens as colored pills inside
  // the critique writing surface. The extension registers globally but gates
  // itself to the Critique Workspace modal, so other composers are unaffected.
  // EXPERIMENTAL core API — isolated and degrades gracefully (if it changes,
  // pills stop rendering; the markdown text is untouched).
  api.registerRichEditorExtension?.(annotationPillExtension);

  // Edit Visual Critique post-menu button.
  //
  // Transformer shape (verified against current Discourse core,
  // `frontend/discourse/app/components/post/menu.gjs`):
  //   ({ value: dag, context: { post, buttonKeys, … } }) => …
  // — `value` is the DAG of menu buttons keyed by
  // `buttonKeys.{REPLY,EDIT,SHOW_MORE,…}`; `context.post` is the
  // post model for the post whose menu is being built.
  //
  // `dag.add(key, Component, { after: [buttonKeys.EDIT] })` slots
  // our entry immediately after the standard Edit button so the two
  // edit affordances sit next to each other. The button only joins
  // the DAG when the post has visual notes AND the viewer can edit
  // — anonymous viewers, posts without visual notes, and viewers
  // without edit permission all skip the `dag.add` call entirely.
  // The component's `shouldRender` repeats the check so per-render
  // state changes (e.g. `can_edit` flipping) hide the button cleanly.
  api.registerValueTransformer(
    "post-menu-buttons",
    ({ value: dag, context: { post, buttonKeys } }) => {
      // Show for posts carrying EITHER visual-notes metadata OR a
      // processing-example payload — both flavours are
      // plugin-created replies that should round-trip through the
      // workspace modal. The label stays "Edit Visual Critique"
      // (intentional naming continuity even though "visual" no
      // longer strictly matches example-only posts).
      if (!post?.npn_visual_notes && !post?.npn_processing_example) {
        return;
      }
      if (!post?.can_edit) {
        return;
      }
      dag.add("npn-edit-visual-critique", NpnEditVisualCritiqueButton, {
        after: [buttonKeys.EDIT],
      });
    }
  );

  const siteSettings = api.container.lookup("service:site-settings");
  const currentUser = api.container.lookup("service:current-user");

  // Keep the author's list of critics still waiting on a response current
  // as they post, so "Respond to 3 critiques" counts down without a reload.
  api.onAppEvent("post:created", (post) => {
    markAnswered(
      api.container.lookup("controller:topic")?.model,
      post,
      currentUser
    );
  });

  // The "answer everyone in one post?" composer notice, raised by the
  // per-post Reply button when a topic author starts replying to one
  // critic while others are waiting.
  api.registerValueTransformer(
    "composer-message-components",
    ({ value: components }) => {
      components["npn-combine-replies"] = NpnCombineRepliesMessage;
      // One name per line ↔ all names on one line, offered right after
      // "Respond to critiques" pre-fills the mentions.
      components["npn-mention-layout"] = NpnMentionLayoutMessage;
    }
  );

  // "Reply to Sarah" on each post's Reply button, so it can't be mistaken
  // for the footer button that replies to the whole topic. Core hard-codes
  // one shared label for both, so we swap the post-menu button component;
  // everything but the label mirrors core's.
  if (
    siteSettings?.npn_critique_reply_enabled &&
    siteSettings?.npn_critique_reply_named_reply_buttons
  ) {
    api.registerValueTransformer(
      "post-menu-buttons",
      ({ value: dag, context: { buttonKeys } }) => {
        dag.replace(buttonKeys.REPLY, NpnReplyToNameButton);
      }
    );
  }

  if (!siteSettings?.npn_critique_reply_enabled) {
    return;
  }
  if (!siteSettings?.npn_critique_reply_debug_enabled) {
    return;
  }
  if (!currentUser?.staff) {
    return;
  }

  api.onPageChange(() => {
    const topicController = api.container.lookup("controller:topic");
    const topic = topicController?.model;
    if (!topic) {
      return;
    }

    const metadata =
      topic.get?.("npn_critique_reply") ?? topic.npn_critique_reply;
    if (!metadata) {
      return;
    }

    // eslint-disable-next-line no-console
    console.info("[npn-critique-reply] topic metadata", {
      topicId: topic.id,
      metadata,
    });
  });
});
