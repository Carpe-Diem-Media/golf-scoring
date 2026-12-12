// The current LiveView render is the only cached copy. Never restore standings
// from browser storage or from the pending score queue.
const freshFor = 60_000
const retainFor = 180_000
// Up to one side per player on each of the two tracks at the target event size.
const maxOfflineRows = 2 * 144
const sessionChannel = "golf-staff-session"

export function invalidateStandings() {
  const channel = new BroadcastChannel(sessionChannel)
  channel.postMessage("invalidate")
  channel.close()
}

export default {
  mounted() {
    const snapshot = this.el
    const root = snapshot.closest("#round-leaderboard")
    const status = root.querySelector("#standings-status")
    const {scope, snapshotAt} = snapshot.dataset
    const timestamp = Date.parse(snapshotAt)
    const received = Date.now()
    const rowCount = snapshot.querySelectorAll("tbody tr").length
    const lifetime = new AbortController()
    const options = {signal: lifetime.signal}
    const channel = new BroadcastChannel(sessionChannel)
    let stale = false
    let expired = false
    const observer = new MutationObserver(() => {
      if (snapshot.isConnected) purge()
    })

    this.dispose = () => {
      lifetime.abort()
      channel.close()
      observer.disconnect()
      clearTimeout(this.freshTimer)
      clearTimeout(this.expiryTimer)
    }

    const purge = () => {
      observer.disconnect()
      snapshot.replaceChildren()
      expired = true
      status.textContent = "Standings are unavailable. Refresh to check access."
    }

    const check = () => {
      if (expired) return
      const age = Date.now() - received
      stale ||= !navigator.onLine || age >= freshFor
      if (!scope || scope !== root.dataset.scope || scope !== snapshot.dataset.scope ||
          snapshot.dataset.tracks !== "standard-mystery-v1" ||
          !Number.isFinite(timestamp) || snapshot.dataset.snapshotAt !== snapshotAt ||
          (stale && rowCount > maxOfflineRows) || age < 0 || age >= retainFor) {
        purge()
        return
      }

      const time = new Date(timestamp).toLocaleString()
      status.textContent = stale ? `Stale standings. Not current. Last updated ${time}` : `Updated ${time}`
    }

    this.markStale = () => {
      stale = true
      check()
    }
    // LiveView keys each successful read separately. An in-place change to
    // this snapshot cannot be a new authorized read.
    observer.observe(snapshot, {childList: true, subtree: true, characterData: true,
      attributes: true, attributeFilter: ["data-snapshot-at", "data-scope", "data-tracks"]})
    observer.observe(root, {attributes: true, attributeFilter: ["data-scope"]})
    channel.onmessage = () => {
      purge()
      window.location.reload()
    }
    window.addEventListener("offline", this.markStale, options)
    // A short outage can leave the socket open. Only a new render clears stale.
    window.addEventListener("online", () => {
      this.pushEvent("refresh").catch(this.markStale)
    }, options)
    window.addEventListener("pagehide", purge, options)
    document.addEventListener("visibilitychange", check, options)
    this.freshTimer = setTimeout(this.markStale, freshFor)
    this.expiryTimer = setTimeout(purge, retainFor)
    check()
  },

  disconnected() { this.markStale() },
  destroyed() { this.dispose() },
}
