# Captive Portal: Internet for a Review Click

## Purpose

A BuckitUp device with an upstream on `eth0` (LAN profile `:internet`) shares
that internet with phones on its Wi-Fi (`wlan0`, SSID `BuckitUp.app`). Today
every phone gets it unconditionally (`FORWARD -i wlan0 -j ACCEPT`).

The venue wants something back: a Google review. This requirement gates the
shared internet behind a captive portal:

1. A phone joins the Wi-Fi. Its internet is closed.
2. The phone's OS detects the portal and opens a page on the device.
3. The page has one link. Following it opens the internet for that phone and
   redirects to the venue's Google review page.
4. The internet stays open while the phone holds its DHCP lease. When the
   lease is gone, it closes again.

**Not a goal:** checking that a review was actually written. We cannot see
Google's side. The portal asks for a review; the click is what opens access.

---

## Scope

- Only `wlan0` is gated. `eth0` (upstream or LAN replacement) and `usb0` are
  untouched.
- Only in LAN profile `:internet`. In `:no_internet` there is no internet to
  gate: the portal is off and every rule of this spec is absent.
- IPv4 only, like the rest of the device's networking.
- The device's own services (chat on 80/443, DNS on 53, DHCP) stay reachable
  for every phone, open or closed.

---

## Flow

```
phone                      device (platform + chat)                internet
  | DHCP ----------------->  udhcpd lease {ip, mac}
  | GET http://captive.apple.com/hotspot-detect.html
  |   (tcp/80 of a closed client: DNAT → 192.168.25.1:80)
  | <---------------------  302 https://buckitup.app/captive
  | GET /captive  ------->  page with one link
  | GET /captive/go ----->  chat: ip → mac (leases)
  |                         chat → platform: {:captive_allow, ip, mac}
  |                         platform: open rules, reply :ok
  | <---------------------  302 <google review url>
  | GET google ---------------------------------------------------------> open
  ...
  lease of {ip, mac} gone → platform removes the rules → closed again
```

---

## Platform

### Firewall layout

A dedicated chain set, owned by one module, `Platform.Network.Captive`. No
other code adds or checks `wlan0` forwarding rules.

**filter:**

```
FORWARD  -i wlan0 -o eth0 -j CAPTIVE
CAPTIVE  -s <ip> -m mac --mac-source <mac> -j ACCEPT     # one per open client
CAPTIVE  -p tcp -j REJECT --reject-with tcp-reset
CAPTIVE  -j REJECT --reject-with icmp-port-unreachable
```

- Every packet is checked against `{ip, mac}`, with no
  `RELATED,ESTABLISHED` shortcut before `CAPTIVE`. Removing a client's rule
  cuts its open connections at once; no `conntrack` tool is needed (there is
  none in the firmware).
- `REJECT`, not `DROP`: apps and the OS fail fast instead of waiting for
  timeouts.
- Return traffic (`eth0 → wlan0`) is unchanged.

**nat:**

```
PREROUTING -i wlan0 -j CAPTIVE_NAT
CAPTIVE_NAT -d 192.168.25.1 -j RETURN
CAPTIVE_NAT -s <ip> -m mac --mac-source <mac> -j RETURN  # one per open client
CAPTIVE_NAT -p tcp --dport 80 -j DNAT --to-destination 192.168.25.1:80
POSTROUTING -o eth0 -j MASQUERADE                        # as today
```

Only tcp/80 is redirected. HTTPS to other hosts cannot be intercepted
without a certificate error; it is rejected by `CAPTIVE` instead.

**Why `{ip, mac}` and not `ip` alone:** after a lease expires, udhcpd may give
the same IP to another phone. The pair keeps that phone closed.

Kernel modules needed (`xt_mac`, `REJECT`, NAT, `conntrack`) are enabled as
modules in `bktp_rpi4/configs/linux-6.6.defconfig`. Check the same for the
`nerves_system_rpi4` target before relying on it.

### Rule lifecycle

`Platform.Network.Captive` is a GenServer:

- **Install:** when the LAN profile becomes `:internet`, install the chains
  (idempotently: flush and rebuild). When it leaves `:internet`, remove them
  and restore no `wlan0 → eth0` forwarding at all (there is no upstream).
- **Allow:** `{:captive_allow, ip, mac}` from chat:
  - refuse unless `{ip, mac}` is in the current `wlan0` leases;
  - insert the `CAPTIVE` and `CAPTIVE_NAT` rules (no duplicate if present);
  - reply `{:platform_response, {:captive_allowed, ip, :ok}}` only after
    both rules are in, so chat redirects to Google only when it will load.
- **Close:** subscribe to `["interface", "wlan0", "dhcpd", "leases"]`
  (published by VintageNet on every lease-file write). On each update, every
  open `{ip, mac}` that is missing, or present with `leasetime == 0`, has its
  rules removed.
- **State:** open clients live in the GenServer only. A reboot closes
  everyone; their phones see the portal again. That is acceptable: leases do
  not survive a reboot either (udhcpd's lease file is under `/tmp`).
- **Monitor:** a periodic check (same cadence as `IptablesMonitor`) compares
  the installed rules with the state and rebuilds on drift.

### Changes to existing code

- `Platform.Application` (target start): drop the hard-coded
  `FORWARD -i wlan0 -j ACCEPT`. Keep `ip_forward`, `MASQUERADE` and the
  `eth0` `RELATED,ESTABLISHED` INPUT rule.
- `Platform.Network.IptablesMonitor`: stop checking and re-adding
  `FORWARD … wlan0 … ACCEPT` (it would reopen the internet for everyone).
  The `:forward` check becomes "`CAPTIVE` chain installed", delegated to
  `Platform.Network.Captive`.

### DHCP settings (`wlan0`)

"Lease gone" must happen in minutes, not days:

| Setting | Default (busybox udhcpd) | Required | Why |
|---|---|---|---|
| lease time (option 51) | 864000 s (10 days) | 3600 s | the internet stays open about one lease time after the phone leaves |
| `auto_time` | 7200 s | 60 s | the lease file, and so the leases property, is written only this often |

- Option 51 goes in through VintageNet's integer `options` key
  (`options: %{51 => ...}`): verify the value format udhcpd expects for a
  numeric option code.
- A phone that stays connected renews at half the lease time and keeps its
  internet indefinitely. Phones rarely send DHCPRELEASE; leaving the Wi-Fi
  closes access when the lease runs out, up to 3600 + 60 s later.

### ChatBridge

New messages, same conventions as the LAN and Wi-Fi ones:

| Direction | Message |
|---|---|
| chat → platform | `{:captive_allow, ip, mac}` |
| platform → chat | `{:platform_response, {:captive_allowed, ip, :ok \| {:error, reason}}}` |
| chat → platform | `:captive_status` |
| platform → chat | `{:platform_response, {:captive_status, %{enabled: bool, open: [%{ip, mac}]}}}` |

The lease lookup (`ip → mac`) is done by platform from the leases property;
chat may send `mac: nil` and let platform fill it in. This keeps VintageNet out
of chat.

---

## Chat

### OS probe handling

A plug, early in the endpoint (before routing and before any `force_ssl`),
active only when the device reports the portal as enabled:

- Request `Host` is not the device's domain, not `192.168.25.1`, and the
  request came in on port 80 → `302 https://<domain>/captive`.
  This covers every OS probe without listing them:
  - Apple: `captive.apple.com/hotspot-detect.html`
  - Android: `connectivitycheck.gstatic.com/generate_204` and vendor variants
  - Windows: `www.msftconnecttest.com/connecttest.txt`
  - Firefox: `detectportal.firefox.com/success.txt`
- Requests for the device's own domain are untouched.

An open client never reaches this plug for foreign hosts: its tcp/80 is no
longer redirected, so the OS probe hits the real server and succeeds. On iOS
the portal sheet's "Cancel" then turns into "Done".

### Pages

- `GET /captive`: static page, self-contained (no CDN, fonts, analytics or
  any other host: the phone is closed while it loads). It shows the venue's
  name, one sentence asking for a review, and one link to `/captive/go`.
- `GET /captive/go`:
  1. take `conn.remote_ip` (no proxy on the device, so it is the phone);
  2. send `{:captive_allow, ip, nil}` and wait for the reply (timeout 5 s);
  3. on `:ok`: `302 <review url>`;
  4. on error or timeout: render `/captive` again with "Try again".
  - A GET is fine: it can only open the requester's own IP, which the
    requester could do by following the link anyway.
  - Rate-limit per IP (reuse `RateLimiter`).

### Review URL setting

- Stored in AdminDB, edited in the admin panel next to the LAN settings.
- Expected form: Google's write-review link for the place
  (`https://search.google.com/local/writereview?placeid=<id>` or the
  `g.page/r/<id>/review` short link).
- Empty setting: the portal is disabled even in `:internet`
  (platform gets told to open `wlan0` forwarding as today). Turning the
  portal on is therefore one admin action: set the URL.

### HTTPS

The device's certificate (`cert/buckitup.app/`, Sectigo DV, SAN
`buckitup.app`, `www.buckitup.app`, valid until 2027-02-08) is trusted by the
OS portal browsers. The device's DNS already answers `buckitup.app` with
`192.168.25.1`, so `https://buckitup.app/captive` loads on a closed phone.

A firmware built without `DOMAIN` falls back to `demo.buckitup.org`, which has
no certificate, and serves HTTP only. The redirect target then must be
`http://<domain>/captive`; the plug builds it from the endpoint's URL config.

---

## Known UX limits

- **iOS portal sheet (CNA):** the Google link opens inside the sheet, which
  has no cookies, so the user must sign in to Google there. There is no
  reliable way to hand off to Safari or the Google Maps app from the sheet.
  Mitigation to try on a real iPhone before release:
  1. redirect straight to `g.page/r/<id>/review` (a universal link may or may
     not open Google Maps from the sheet);
  2. if not, after opening, show a "You're online, tap Done" page with the
     review link and a QR code, instead of redirecting.
  Which of the two ships is decided by that test.
- **Android:** the "Sign in to network" view can open the link in the
  default browser; no known issue.
- **MAC rotation:** iOS and Android keep one random MAC per network by
  default. A phone that rotates it (iOS "Rotate" setting) gets a new lease and
  sees the portal again. Acceptable.
- **Hard-coded DNS / DoH:** a phone using its own DNS cannot resolve until
  open. OS probes still go out as plain HTTP to an IP the phone resolved via
  the device's DHCP DNS, so the portal is still detected.

---

## Possible later addition

DHCP option 114 (RFC 8910, Captive-Portal API, iOS 14+ / Android 11+): the
device announces `https://<domain>/captive-api`, and the phone asks it
whether it is captive instead of relying on probe interception. Needs a JSON
endpoint (`{"captive": bool, "user-portal-url": ...}`) and the option passed
through udhcpd. Not part of this requirement.

---

## Testing

**Platform (host):**

- rule builder: given state, produces the exact `iptables` argument lists
  (install, allow, close, uninstall); no shell in unit tests (Rewire the
  command runner).
- lease diff: open set × leases update → set of `{ip, mac}` to close
  (missing, `leasetime == 0`, same IP with another MAC).
- allow refused for an `{ip, mac}` not in leases.
- profile switch `:internet` ↔ `:no_internet` installs / removes chains.
- `IptablesMonitor` no longer re-adds `FORWARD -i wlan0 -j ACCEPT`.

**Chat:**

- probe plug: foreign `Host` on port 80 → 302 to `/captive`; own domain
  untouched; disabled portal → untouched.
- `/captive/go`: success → 302 to the configured URL; platform error or
  timeout → page with retry; rate limit.
- `/captive` page has no reference to any other host.

**On device (manual, before release):**

- iPhone, Android, Windows laptop, macOS: portal appears, link opens the
  internet, Google review page loads.
- Phone leaves; internet closes within lease time + `auto_time`.
- Two phones: opening one does not open the other.
- Reboot: everyone closed, portal shown again.

---

## Open questions

- Lease time: 3600 s is a guess. Shorter closes sooner after a guest leaves
  but costs more DHCP traffic; venue preference decides.
- Is the review URL per device (AdminDB) enough, or should it come from the
  device's origin settings so it syncs with the origin?
- Page text and language(s) of `/captive`.
