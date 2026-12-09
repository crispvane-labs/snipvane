/**
 * The small part of IndexedDB that the vault uses, which Node does not have. As in a browser, reading a key that does not
 * exist succeeds with `undefined`, and requests of one transaction are not mixed with those of another.
 */
export function createFakeIndexedDb(tables = new Map()) {
  class Transaction {
    #requests = [];

    constructor() {
      setTimeout(() => {
        while (this.#requests.length > 0) {
          this.#requests.shift()();
        }
        this.oncomplete?.();
      });
    }

    #request(action) {
      const request = { result: undefined };
      this.#requests.push(() => {
        request.result = structuredClone(action());
        request.onsuccess?.();
      });
      return request;
    }

    objectStore(name) {
      const table = tables.get(name);
      const write = (value) => {
        const key = table.keyPath ? value[table.keyPath] : table.rows.size + 1;
        if (key === undefined) {
          throw new Error("DataError: the value has no key");
        }
        table.rows.set(key, structuredClone(value));
        return key;
      };
      return {
        get: (key) => this.#request(() => table.rows.get(key)),
        getAll: () => this.#request(() => Array.from(table.rows.values())),
        put: (value) => this.#request(() => write(value)),
        add: (value) => this.#request(() => write(value)),
        clear: () => this.#request(() => table.rows.clear()),
      };
    }
  }

  const database = {
    objectStoreNames: { contains: (name) => tables.has(name) },
    createObjectStore(name, { keyPath }) {
      tables.set(name, { keyPath, rows: new Map() });
    },
    transaction: () => new Transaction(),
  };

  return {
    open() {
      const request = { result: database };
      setTimeout(() => {
        request.onupgradeneeded?.();
        request.onsuccess?.();
      });
      return request;
    },
    /** What restoring this device from a backup made now would give. */
    copy: () => createFakeIndexedDb(structuredClone(tables)),
  };
}
