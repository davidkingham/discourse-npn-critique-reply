import loadRichEditor from "discourse/lib/load-rich-editor";

// Long enough for a slow connection. One that is slower still gets the plain box.
const GIVE_UP_MS = 10000;

/**
 * Resolves once the code of Discourse's rich editor is there. That is a file of
 * its own, and a lost request for it rejects. So does one that stays silent.
 */
export async function richEditorLoads(
  load = loadRichEditor,
  giveUpMs = GIVE_UP_MS
) {
  let timer;
  const silent = new Promise((_, reject) => {
    timer = setTimeout(
      () => reject(new Error("The rich editor didn't answer")),
      giveUpMs
    );
  });

  try {
    await Promise.race([load(), silent]);
  } finally {
    clearTimeout(timer);
  }
}
