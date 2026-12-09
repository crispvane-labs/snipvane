/** A stand-in for an area of `chrome.storage`. */
export function createStorageArea() {
  const values = new Map();
  return {
    async get(keys) {
      return Object.fromEntries([keys].flat().filter((key) => values.has(key)).map((key) => [key, structuredClone(values.get(key))]));
    },
    async set(entries) {
      for (const [key, value] of Object.entries(entries)) {
        values.set(key, structuredClone(value));
      }
    },
    async remove(keys) {
      for (const key of [keys].flat()) {
        values.delete(key);
      }
    },
  };
}
