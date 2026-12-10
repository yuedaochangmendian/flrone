package io.flrone.bridge

/**
 * The staleness guard of the LAN listener form (transport invariant 4: a save
 * carries the explicit revision the form was opened on).
 *
 * The host revision is the pair the switch is derived from — the inbound port
 * and address. A form that sent a revision which no longer matches is saving
 * over someone else's change, so [lanSet] refuses it. An absent or empty
 * revision is an older UI without the guard; it keeps the last-write-wins
 * behavior instead of failing every save from it.
 */
object LanRevision {

    fun current(port: Int, address: String): String = "$port-$address"

    fun matches(sent: String?, current: String): Boolean =
        sent.isNullOrEmpty() || sent == current
}
