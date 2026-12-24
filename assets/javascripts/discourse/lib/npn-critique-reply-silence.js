// A connection can fall silent: nothing arrives, and nothing fails either. A
// total limit would also stop a slow phone that is getting there, so this goes
// by signs of life. A forum that is there answers sooner than this once it has
// everything: Discourse stops its own work after 30 seconds, and the web server
// in front of it answers for it after 60.
export const SILENCE_MS = 90000;

// A timer that fires this much too late belongs to a page that was asleep. The
// answer may have come in the meantime.
const ASLEEP_MS = 5000;

/**
 * Calls `stop` when a request has shown no progress for SILENCE_MS.
 *
 * @param {XMLHttpRequest} xhr — not sent yet
 * @param {Function} stop
 */
export function whenSilent(xhr, stop) {
  let timer;
  let due;

  const wait = () => {
    clearTimeout(timer);
    due = Date.now() + SILENCE_MS;
    timer = setTimeout(() => {
      if (Date.now() - due > ASLEEP_MS) {
        wait();
      } else {
        stop();
      }
    }, SILENCE_MS);
  };

  xhr.upload?.addEventListener("progress", wait);
  xhr.upload?.addEventListener("load", wait);
  xhr.addEventListener("progress", wait);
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
