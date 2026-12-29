# discourse-npn-critique-reply

A Discourse plugin that adds a **visual critique workspace** to photo-submission
topics on Nature Photographers Network (NPN). On an eligible topic it surfaces a
"Critique with tools" button and an invitation panel that open a large modal where a
critic can annotate the submitted image, write structured feedback, and post it
as a **normal Discourse reply**.

It is the read-side companion to
[`discourse-npn-submissions`](https://github.com/davidkingham/discourse-npn-submissions):
that plugin creates the submission topics and writes the metadata this plugin
consumes. See [Relationship to discourse-npn-submissions](#relationship-to-discourse-npn-submissions).

## What the workspace does

- Shows the submitted image(s) and the photographer's structured request
  ("Feedback Requested", "About this image", …) pinned above the editor.
  The pins show a plain-text excerpt while collapsed (line-clamping formatted,
  multi-paragraph text overlapped); "Show more" reveals the full formatted
  text.
- **Guidance that follows the request**: the "Questions to consider" adapt to
  the critique style and feedback focus
  (`lib/npn-critique-reply-prompts.js`). See
  [Artistic focus guidance](#artistic-focus-guidance).
- **Visual annotations** on a Konva canvas: crop suggestions, eye-path, area
  markers (freehand, oval or rectangle), arrows, rotate/flip. The annotated image is flattened to a JPEG and
  posted into the reply; the annotation schema is stored on the post custom
  field `npn_visual_notes` so the critique can be reopened and re-edited.
  In the posted critique, pressing a marker (1, A1, Crop) opens the marked-up
  image it refers to.
- **The photograph, larger**: with no annotation tool chosen, pressing the
  photograph, or the empty space beside it, opens the same full-size view as
  "View Full Size". A chosen tool owns every press.
- **In a short window**: the docked workspace is too low there to show the
  photograph and the text, so in a window under 600px high (a browser zoomed in
  to 150%, say) it opens full screen. The ⤢ button goes back to the docked
  panel, and a critic who has set a height for the panel keeps it docked.
- **Processing example** (optional): download the reference image, process it
  externally, and re-upload one example (post custom field
  `npn_processing_example`). Gated globally and per-topic.
  Pressing the example in the workspace, or the empty space beside it, opens
  it larger, whatever tool is chosen: the tools only draw on the photograph.
- **Server-side drafts**: in-progress critiques autosave to the `PluginStore`
  and can be minimized to a persistent dock and resumed across devices. The
  critic can write while the saved draft loads, and it goes in front of what
  they wrote. The image tools, posting and saving wait for it. If it can't be
  loaded, the critic tries again or starts fresh, and only then is anything
  saved over it. A draft that hasn't changed since it was loaded or saved isn't
  saved again: the critic may have written more on another device, or discarded
  it there. When only the view has changed, like the photograph shown, only that
  is saved, and only if the draft on the server is still the same one. A draft
  is kept for 30 days (a setting) after it was last saved or opened.
- **Always a box to write in**: Discourse's rich editor is a file of its own. If
  it's lost on the way, or silent for ten seconds, the workspace opens with
  Discourse's plain Markdown box and a line that says so. The member's own choice
  of editor doesn't change, and the rich editor is back after a reload.
- **Photographs in the text**: a photograph that is pasted into the text, or
  dropped on it, goes through Discourse's own uploader, with the same site
  settings, limits and messages as in the reply box (`WorkspaceUploads`). Post
  and preview wait for it. If it can't be uploaded, the member is told and
  the critique waits for another press. A draft never holds a half-uploaded one,
  and Discourse keeps the files that a waiting draft uses.
- **Unfinished critiques**: while a member has a saved draft, one line on Home
  leads back into the one saved last, with one press. All of them are on the
  member's Drafts page, above Discourse's own, with the day each one is kept
  until (`UnfinishedCritiques`). Only drafts on a photograph that the member can
  still open and critique are listed, and only that member is told of them. The
  line goes when the critique is posted or discarded, also on their other
  devices.
- **Edit Visual Critique**: a post-menu button reopens a posted critique for
  editing (`PostRevisor` under the hood). It can't be edited before its text
  has loaded; if that fails, the critic tries again.
- **Leaving with unsaved work**: an edit has no draft, so every way out of a
  changed one (the X, Escape, Cancel, Back, a link, another dialog) asks first,
  with Discourse's own question. A new critique saves its draft on the way out,
  and asks only when that fails or while a voice note is being recorded. It
  also saves as the page closes or goes out of sight, since a phone may close a
  tab without asking.
- **Posting while recording** ends the voice note and includes it. If it can't
  be uploaded, the critique isn't posted, and the recorder says why.
- **Losing the connection while posting**: the workspace asks the forum what
  became of the critique, every few seconds until it answers. If it was posted,
  the critic goes to it, or can update it if they have changed something since.
  If it wasn't, they are told, and it won't be posted later either. Every press
  of Post Critique has its own key, which the post keeps, so a critique isn't
  posted twice and is never mistaken for another. A posted critique only takes
  along the draft that it was written from (`PostAttempt`, `DraftStore`).

The reply is created through the standard `PostCreator` / `PostRevisor` (no
guardian skipping), so critiques are ordinary posts — nothing about reading,
moderation, search, or backup changes.

## Artistic focus guidance

Artistic / Expressive requests tended to come back as technical checklists, so
when an **image** submission has `feedback_focus: artistic_expressive` the
workspace steers the critic toward the request (`isArtisticFocus` in the
modal). Composition and processing stay in scope; the copy asks that
suggestions be tied to how they change the mood. Projects, Technical and
Artistic + Technical requests are unaffected.

- A directive line under the request values ("{Name} asked for artistic
  feedback. Start with how the image feels to you…").
- A mood-first placeholder in the Overall Critique editor.
- "Questions to consider" for Standard and In-depth become a sequence: what do
  you feel, what in the image creates that, would anything deepen it or should
  it be left alone. The usual "what feels unresolved" closer is dropped, so the
  request never implies something must be fixed.
- The photographer's stated intent is pinned beside the ask, labelled with the
  field's own heading: "What I'm Trying to Express or Explore", else "Why This
  Image?", else "About This Image". Text only; hidden when the field has none.
- Crop and Attention note placeholders ask how the mark changes the feeling.
- A reminder on the preview step. It never blocks posting.

All copy lives under `npn_critique_reply.modal.artistic_focus` and
`npn_critique_reply.visual_notes.artistic_*` in `client.en.yml`. There is no
setting; the behaviour keys off the topic's feedback focus. The regular reply
composer's request strip (below) carries the same one-line guidance, and
`discourse-npn-submissions` adds a matching line to the generated post.

## In the regular reply composer

Critics don't have to choose the workspace up front. On a reply to the topic
or its first post (anyone but the topic author), a strip above the composer
fields offers:

- **The request**: what the photographer asked for
  (`npn_critique_reply_composer_request_hint`).
- **Use critique tools**: moves the reply typed so far into the workspace. The
  composer closes and its draft is dropped, so the text lives in one place; an
  existing workspace draft gets the text appended to its Overall Critique. The
  same action is in the composer toolbar's options menu, because on phones core
  slides the editor over the strip while typing
  (`npn_critique_reply_composer_workspace_button`).
- **Show image**: a collapsible, resizable panel with the submitted image
  above the editor; click the image for the full-size lightbox. Hidden until
  opened; the open/closed choice and height are remembered per browser. With
  several versions or project images, pills switch between them, and the
  submissions plugin's project thumbnail strip opens the clicked image here
  (app event `npn-critique-reply:show-composer-image`). Desktop and tablet
  only (`npn_critique_reply_composer_image_panel`).

## Reply buttons

The plugin owns the reply buttons so each says what it does:

- **Footer**: critics see "Critique with tools" and "Reply to topic" (or the
  category's label) side by side; the topic author sees "Respond to critiques",
  which opens one reply pre-filled with an @mention per unanswered critic.
- **Posts**: "Reply to <name>" on every post except the first. The first post's
  button replies to the topic as a whole, so it reads the category's label, or
  plain "Reply".

Core hides the "in reply to" marker on a reply that lands directly below the
post it answers (site setting `suppress reply directly above`). Members read
that as the reply having gone to the wrong place; turn the setting off if
that comes up.

## Project critiques

For image-method project critiques (when `discourse-npn-submissions` is
installed), the left pane shows the **project wall** instead of one
reference image: every image at true proportions with its number, alternates
below, the photographer's requested feedback types and presentation goal on
top. From the wall a critic can:

- **View the project**: step through the images full-screen, in order.
- **Open an image**: switch to the familiar single-image view with every
  visual tool; "Back to project" returns to the wall.
- **Suggest an edit**: tag images strongest / keep / unsure / cut
  (alternates: bring in), then "Add edit to critique" inserts one grouped
  contact-sheet image into the overall critique (re-adding replaces it).
- **Suggest a sequence**: the inline sequence builder.

Older project topics without a submission record also get the workspace and
the wall when the submissions plugin exposes their images (its tag fallback);
there, images open larger rather than in the single-image view.

The wall/open-image view and the tags are saved with the draft
(`project_view`, `project_edit_tags`; see `DraftNormalizer`). Writing stays
long-form; the tools only drop images into the text.

## How eligibility works — where the button appears

There is **no dedicated route**; the UI injects into the normal topic view via
plugin outlets. A topic is critique-eligible when ALL of these hold
(`assets/javascripts/discourse/lib/npn-critique-reply-eligibility.js`):

1. `npn_critique_reply_enabled` is on.
2. The topic is open (not closed/archived) and the user can reply.
3. **Category gate** — `npn_critique_reply_enabled_category_ids`:
   - If non-empty → the topic's category must be in the list.
   - **If empty (default) → the topic must carry submission metadata** (i.e.
     `discourse-npn-submissions` wrote its `npn_*` fields to it). This is the
     zero-config path: the workspace lights up on every submission topic.
4. **Group gate** — the user is in `npn_critique_reply_allowed_group_ids` (staff
   bypass). The server decides this and the visual-notes groups, and tells the
   browser through the `current_user` serializer.

**On their own photograph** a member isn't invited to critique it: no panel
below the first post and no workspace button in the footer. With a saved draft
there, the panel shows as "Resume your critique draft". Quoting a reply still
offers the workspace beside the normal reply, for an answer with marks on the
photograph.

## Configuration

All settings live under **Admin → Settings → Plugins** (filter: `npn_critique`).

| Setting | Default | Purpose |
| --- | --- | --- |
| `npn_critique_reply_enabled` | `true` | Master on/off. |
| `npn_critique_reply_enabled_category_ids` | "" | Categories where the workspace is offered. **Empty → offered on any topic carrying submissions metadata.** If you restrict this, add every submission category (including the New Members Area category) you want critiques on. |
| `npn_critique_reply_allowed_group_ids` | "" | Groups whose members may critique (staff always may). |
| `npn_critique_reply_show_below_op` | `true` | Show the invitation panel below the first post. |
| `npn_critique_reply_button_label` | "" | Overrides the label of the button that opens the workspace ("Critique with tools" in the footer). |
| `npn_critique_reply_footer_takeover` | `true` | Footer reply area chosen by viewer: critics see "Critique with tools" and "Reply to topic" side by side (the first highlighted until they have posted, the second after); everyone else sees "Reply to topic" or the category label. Hides the native Reply. Off → the workspace button beside the native Reply. |
| `npn_critique_reply_footer_reply_labels` | "" | Footer reply label per category, entries written `category:Label` (id, slug, or `parent/child` slug). Unlisted → "Reply to topic". The first post's Reply button uses the same label (unlisted → "Reply"). |
| `npn_critique_reply_respond_to_critiques` | `true` | Authors get a "Respond to critiques" footer button: one reply pre-filled with an @mention per unanswered critic. |
| `npn_critique_reply_combine_replies` | `true` | Authors: "Add <name> to reply" on post buttons while a reply is open, and a composer notice offering to add other waiting critics. |
| `npn_critique_reply_named_reply_buttons` | `true` | Per-post Reply buttons read "Reply to <name>" (the first post's reads the category label or "Reply"). |
| `npn_critique_reply_composer_request_hint` | `true` | Show the photographer's request at the top of the regular reply composer. |
| `npn_critique_reply_composer_workspace_button` | `true` | "Use critique tools" in the regular reply composer: moves the reply into the workspace. |
| `npn_critique_reply_composer_image_panel` | `true` | "Show image" in the regular reply composer: collapsible, resizable image panel (desktop and tablet). |
| `npn_critique_reply_visual_notes_enabled` | `false` | Enable the visual-annotation canvas. |
| `npn_critique_reply_visual_notes_allowed_group_ids` | "" | Groups allowed to use visual notes (empty → staff only). |
| `npn_critique_reply_processing_examples_enabled` | `true` | Global gate for the processing-example workflow (per-topic override via the `npn_processing_examples_allowed` custom field written by the submissions form). |
| `npn_critique_reply_server_drafts_enabled` | `true` | Autosave in-progress critiques server-side. |
| `npn_critique_reply_draft_ttl_days` | `30` | How long server drafts are retained. |
| `npn_critique_reply_rich_editor_experiment` | `true` | Use the WYSIWYG (ProseMirror) critique field; set `false` to fall back to a plain textarea. |
| `npn_critique_reply_docked_experiment` | `false` | Experimental docked (side-panel) workspace layout. |
| `npn_critique_reply_voice_note_experiment` | `false` | Experimental voice notes with pointer replay in the workspace. |
| `npn_critique_reply_voice_note_max_seconds` | `180` | Longest voice note, in seconds. |
| `npn_critique_reply_fontawesome_pro_light_icons` | `false` | Use FontAwesome Pro light icons (dev environments have no Pro fonts). |
| `npn_critique_reply_debug_enabled` | `false` | Verbose client/server debug logging. |

## Relationship to discourse-npn-submissions

This plugin is a **read-side consumer** of `discourse-npn-submissions`. There are
no direct API calls between them — the contract is the shared `npn_*`-prefixed
topic custom fields and `topic_view` serializer attributes the submissions plugin
writes:

- **Presence** — `npn_submission_type` / `npn_submission_schema_version` mark a
  topic as a submission (the signal used when the category gate is empty).
  Normalized for the client by
  `lib/discourse_npn_critique_reply/topic_metadata_reader.rb` into the
  `npn_critique_reply` serializer object.
- **Image** — `npn_original_primary_image_upload_id` /
  `npn_original_image_upload_ids` / `npn_original_primary_image_url` populate the
  full-resolution annotation canvas and the multi-image picker. When absent
  (pre-plugin / imported topics), the workspace falls back to the topic
  thumbnail.
- **Structured ask** — live `topic_view` attributes (`npn_feedback_requested`,
  `npn_about_this_image`, `npn_technical_details`, …) populate the pinned
  request panel; the workspace falls back to the cooked OP body when they're
  absent.

### New Members Area images

New Members Area image submissions (`new_member_image`) are supported with full
parity: the submissions plugin puts them on the image-version surface
(`Submission::IMAGE_VERSION_TYPES`) and maps `npn_feedback_requested` from the
new-member `feedback` field, so a new-member image gets the same
full-resolution canvas and pinned ask as a regular critique — while staying out
of the submissions daily limit. If `npn_critique_reply_enabled_category_ids` is
restricted (not empty), **add the New Members Area category to it** for the
button to appear there.

## Server surface

Small engine mounted at `/` (`config/routes.rb`):

| Route | Purpose |
| --- | --- |
| `POST /npn-critique-reply/topics/:topic_id/replies` | Create a critique reply (via `PostCreator`). |
| `POST /npn-critique-reply/topics/:topic_id/replies/settle` | What became of a critique whose answer got lost. |
| `PUT  /npn-critique-reply/posts/:post_id/critique` | Reopen + update a posted critique (via `PostRevisor`). |
| `GET/PUT/DELETE /npn-critique-reply/topics/:topic_id/draft` | Per-user/per-topic workspace draft CRUD. |
| `PUT  /npn-critique-reply/topics/:topic_id/draft/view` | What is on screen, for the draft of a given version. |

Post custom fields: `npn_visual_notes` (JSON annotation schema),
`npn_processing_example`, `npn_critique_key`, `npn_critique_sent_digest` and
`npn_critique_update` (see `PostAttempt`). `topic_view` serializer additions:
`npn_critique_reply` (normalized submission metadata) and `npn_critique_reply_has_draft`.
`current_user` serializer addition: `npn_unfinished_critiques`.

## Installation

Standard Discourse plugin install:

```
cd /var/discourse
# add to containers/app.yml under hooks/after_code:
#   - git clone https://github.com/davidkingham/discourse-npn-critique-reply.git
./launcher rebuild app
```

`discourse-npn-submissions` should be installed alongside it — this plugin is
inert on topics that carry no submission metadata (unless you point
`npn_critique_reply_enabled_category_ids` at categories directly).

For local dev, clone into `plugins/` and restart `ember-cli` + `unicorn`/`puma`.

## Testing

Backend specs (run inside the Discourse repo with plugins loaded):

```
LOAD_PLUGINS=1 bin/rspec plugins/discourse-npn-critique-reply/spec
```

## License

MIT.
