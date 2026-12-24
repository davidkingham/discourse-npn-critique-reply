// Which words of a critique are posted?
//
// On a weak connection a critique can be posted while its answer gets lost.
// The forum can then only be asked about something that both sides know, and
// words won't do: the critic may have gone on writing, or have the same draft
// open twice.
//
// So a workspace has a random key, and takes a new one with every press of
// "Post Critique". The press carries the key and the post keeps it. Each saved
// draft carries the key that its words belong to and the number of the save:
// "<key>.<number>".
//
// The server uses them to find the post of a press, to delete the draft of a
// posted critique and no other, and to notice when a draft goes back to a
// critique that is already posted. See post_attempt.rb.

import randomUUID from "discourse/lib/random-uuid";

export default class PostKeys {
  // Of this workspace, the newest last.
  #keys = [randomUUID()];
  // The draft it was opened with: { version, keys }.
  #opened = null;
  // Key → the critique as it stood at that press, as JSON.
  #presses = new Map();
  #saves = 0;

  // What tells the server which draft is posted now.
  get posted() {
    const { version } = this.#opened ?? {};
    return { keys: [...this.#keys], ...(version != null && { version }) };
  }

  // What goes with an update, so that it can follow one whose answer got lost.
  get all() {
    return [...(this.#opened?.keys ?? []), ...this.#keys];
  }

  // The presses so far, for asking what became of them.
  get pressed() {
    return [...this.#presses.keys()];
  }

  openedWith(draft) {
    // Drafts from before this have no keys.
    this.#opened = { version: draft.version ?? "", keys: draft.keys ?? [] };
  }

  // What goes with a press.
  press(work) {
    const request = { keys: [...this.#keys], draft: this.#opened };
    this.#presses.set(this.#keys.at(-1), work);
    this.#keys.push(randomUUID());
    return request;
  }

  // What goes with a draft. Words that were pressed already, but not saved yet,
  // still belong to that press.
  save(work) {
    const pressed = this.pressed.filter((key) =>
      this.isUnchangedSince(key, work)
    );
    const count = pressed.length
      ? this.#keys.indexOf(pressed.at(-1)) + 1
      : this.#keys.length;
    const keys = [...(this.#opened?.keys ?? []), ...this.#keys.slice(0, count)];
    return { version: `${keys.at(-1)}.${++this.#saves}`, keys };
  }

  // An update is on its way, so the post may hold other words from now on.
  replacePressed() {
    for (const key of this.pressed) {
      this.#presses.set(key, null);
    }
  }

  isUnchangedSince(key, work) {
    return this.#presses.get(key) === work;
  }
}
