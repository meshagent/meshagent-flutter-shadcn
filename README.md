# [Meshagent](https://www.meshagent.com)

### Meshagent Flutter Shadcn

### Website preview storage

Inline website previews support `localStorage` and `sessionStorage` through an
isolated storage adapter. Both support `getItem`, `setItem`, `removeItem`,
`clear`, `key`, `length`, and property access. Values are strings.

Powerboards chooses the scope from the signed-in account, API server, project,
room, and website root. Preview pages in the same scope share storage; other
accounts, rooms, and sites do not. `localStorage` persists across reopening the
preview and browser sessions. `sessionStorage` persists within the application
tab, including preview navigation and reopening, and ends with that browser tab
(subject to the browser's session-restoration behavior). Neither exposes the
application's own storage or login tokens. Callers of `PbWebsitePreviewPane` or
`PbWebsitePreviewFrame` can supply a trusted `storageScope`; omitting it provides
storage only for the lifetime of that frame. Never take the scope from preview
HTML or messages.

The adapter keeps synchronous values inside the sandbox and saves mutations to
the parent asynchronously over a dedicated message port. Abruptly closing the
tab or destroying the preview before queued writes arrive can lose those writes.
Each storage area has a 256 Ki UTF-16-code-unit serialized quota (roughly 512 KiB,
including keys and JSON overhead). Writes exceeding it throw
`QuotaExceededError`. Browser privacy/quota failures are logged in the preview
console and cause subsequent writes to fail. Updates from other previews or
tabs are asynchronous; storage events describe changed individual keys, including
when another preview clears its storage.

This is a compatibility adapter, not a native browser `Storage` object: calling
`Storage.prototype` methods directly on it is unsupported. It applies to inline
HTML previews, not nested frames or workers. URL previews hosted on a separate
origin continue to use that origin's native storage; application-origin URL
previews remain opaque and do not use the adapter. Preview storage is separate
from a published site's storage. API access, CORS, cookies, and sandbox origin
restrictions are unchanged.
