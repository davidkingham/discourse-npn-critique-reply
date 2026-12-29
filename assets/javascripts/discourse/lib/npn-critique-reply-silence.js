// A connection can fall silent: nothing arrives, and nothing fails either. A
// total limit would also stop a slow phone that is getting there, so this goes
// by signs of life. A forum that is there answers sooner than this once it has
// everything: Discourse stops its own work after 30 seconds, and the web server
// in front of it answers for it after 60.
export const SILENCE_MS = 90000;

// The browser only sees a file move into the buffer of the phone or computer, in
// large pieces. On a line of 30 kbit/s they can be more than a minute apart.
const SENDING_MS = 120000;

// Once the last piece is in there, the file counts as out, and nothing shows how
// far it is. So it gets longer: a second for every 4 KB, up to the megabyte or
// so that can be on its way.
const BUFFER_BYTES = 1000000;
const BYTES_PER_MS = 4;

// A timer that fires this much too late belongs to a page that was asleep. The
// answer may have come in the meantime.
const ASLEEP_MS = 5000;

/**
 * Calls `stop` when a request has shown no progress for SILENCE_MS, or longer
 * while a file is on its way.
 *
 * @param {XMLHttpRequest} xhr — not sent yet
 * @param {Function} stop
 */
export function whenSilent(xhr, stop) {
  let timer;
  let due;

  const wait = (ms = SILENCE_MS) => {
    clearTimeout(timer);
    due = Date.now() + ms;
    timer = setTimeout(() => {
      if (Date.now() - due > ASLEEP_MS) {
        wait();
      } else {
        stop();
      }
    }, ms);
  };

  xhr.upload?.addEventListener("progress", () => wait(SENDING_MS));
  xhr.upload?.addEventListener("load", ({ loaded = 0 }) =>
    wait(SILENCE_MS + Math.min(loaded, BUFFER_BYTES) / BYTES_PER_MS)
  );
  xhr.addEventListener("progress", () => wait());
  xhr.addEventListener("loadend", () => clearTimeout(timer));
  wait();
}

/**
 * For the `xhr` option of ajax(): a request that fails, as when the connection
 * drops, once it has gone silent. It needs `ignoreUnsent: false`.
 */
export function openImpatiently() {
  const xhr = window.jQuery.ajaxSettings.xhr();
  whenSilent(xhr, () => xhr.abort());
  return xhr;
}
