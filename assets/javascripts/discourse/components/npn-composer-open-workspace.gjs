import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import { service } from "@ember/service";
import Composer from "discourse/models/composer";
import DButton from "discourse/ui-kit/d-button";
import {
  isCritiqueEligible,
  isOwnPhotograph,
} from "../lib/npn-critique-reply-eligibility.js";
import NpnCritiqueReplyModal from "./modal/npn-critique-reply-modal.gjs";

// True when the reply being written in the native composer could move into
// the Critique Workspace: a new reply aimed at the photograph itself (the
// topic or its first post), by someone other than the photographer, on a
// topic where they may open the workspace.
export function canOpenWorkspaceFromComposer({
  model,
  siteSettings,
  currentUser,
}) {
  const topic = model?.topic;
  if (
    !siteSettings?.npn_critique_reply_composer_workspace_button ||
    !topic ||
    !currentUser ||
    model.action !== Composer.REPLY
  ) {
    return false;
  }
  if (model.post && model.post.post_number !== 1) {
    return false;
  }
  if (isOwnPhotograph({ topic, currentUser })) {
    return false;
  }
  return isCritiqueEligible({ topic, siteSettings, currentUser });
}

// Move the reply being written in the native composer into the Critique
// Workspace. "Moves", not "copies": the composer is closed and its draft
// dropped, so the text lives in one place (the workspace keeps its own
// server draft). If the critic already has a workspace draft on this
// topic, the text is appended to its Overall Critique.
export async function moveReplyToWorkspace(composer, modal) {
  const model = composer?.model;
  const topic = model?.topic;
  if (!topic) {
    return;
  }
  // Read the text before anything is torn down.
  const text = (model.reply ?? "").trim();

  composer.skipAutoSave = true;
  try {
    // Drop the composer's draft so the same text isn't left behind as a
    // second, competing draft. A failure here only leaves that stale
    // draft; the text itself is already in hand.
    await composer.destroyDraft();
  } catch {
    // Carry on: moving the text matters more than tidying the draft.
  }
  try {
    composer.model?.clearState();
    composer.close();
  } finally {
    composer.skipAutoSave = false;
  }

  // Fire-and-forget: modal.show() resolves only when the workspace closes.
  modal.show(NpnCritiqueReplyModal, {
    model: {
      topic,
      metadata: topic.npn_critique_reply ?? null,
      initialText: text.length > 0 ? text : null,
    },
  });
}

// "Use critique tools" in the native composer.
//
// Critics told us they often don't know whether they'll want to mark up
// the image until they are part-way through writing. The footer makes
// them choose up front (workspace or plain reply), and the workspace could
// hand a reply to the composer but not the other way round. This button is
// the way back: it moves the reply typed so far into the workspace.
//
// The same action is in the composer toolbar's options menu (see the
// api-initializer): on phones core slides the editor over this strip
// while you type, so the button alone would be out of reach mid-reply.
export default class NpnComposerOpenWorkspace extends Component {
  @service composer;
  @service modal;
  @service siteSettings;
  @service currentUser;

  @tracked moving = false;

  get show() {
    return canOpenWorkspaceFromComposer({
      model: this.args.model,
      siteSettings: this.siteSettings,
      currentUser: this.currentUser,
    });
  }

  @action
  async open() {
    if (this.moving) {
      return;
    }
    this.moving = true;
    await moveReplyToWorkspace(this.composer, this.modal);
  }

  <template>
    {{#if this.show}}
      <DButton
        class="btn-default btn-small npn-composer-open-workspace"
        @action={{this.open}}
        @disabled={{this.moving}}
        @icon="far-pen-to-square"
        @label="npn_critique_reply.composer_workspace.button"
        @title="npn_critique_reply.composer_workspace.title"
      />
    {{/if}}
  </template>
}
