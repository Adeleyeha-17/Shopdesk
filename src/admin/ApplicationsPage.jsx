// Applications: new shops waiting for you to vet and approve.
import React, { useEffect, useState } from "react";
import { supabase } from "../lib/database.js";
import { errText } from "../lib/helpers.js";
import { dayOf } from "../lib/dates.js";
import {
  photoUrl,
  verifyPhotoLinks,
  removeVerifyPhotos,
} from "../lib/photos.js";
import { introMsg } from "./adminHelpers.js";

// ---------- Applications ----------
export function ApplicationsPage({ d, setModal, load, say }) {
  // a new shop comes here once its owner has sent a photo of their ID; it can be approved once that is checked
  const idOf = d.idChecks || {};
  const all = d.o.applications || [];
  const apps = all.filter((a) => ["pending", "verified"].includes(idOf[a.id]));
  const noId = all.filter((a) => !["pending", "verified"].includes(idOf[a.id]));
  const checks = d.verifies || [];
  return (
    <>
      <div className="page-head">
        <h1>Applications</h1>
        <span className="sub">
          New shops stay closed to customers until you approve them.
        </span>
      </div>
      <p className="note" style={{ maxWidth: 760 }}>
        Before approving: message them, ask for stock photos, check their
        Instagram, and check the account name fits.
      </p>
      {noId.length > 0 && (
        <p className="note">
          {noId.length} more {noId.length === 1 ? "shop hasn’t" : "shops haven’t"} sent their ID yet:{" "}
          {noId.map((a) => a.name).join(", ")}
        </p>
      )}
      {!apps.length && !checks.length && (
        <section className="panel">
          <p className="note">No shops waiting.</p>
        </section>
      )}
      {checks.length > 0 && (
        <div className="cards v-checks">
          {checks.map((c) => (
            <VerifyRow key={c.id} c={c} load={load} say={say} />
          ))}
        </div>
      )}
      <div className="cards">
        {apps.map((a) => (
          <section key={a.id} className="panel app-row">
            <div>
              <h3 style={{ margin: 0 }}>{a.name}</h3>
              <span className="sub">
                /{a.slug} · applied {dayOf(a.created_at)} · {a.owner_email}
              </span>
            </div>
            <dl className="kv">
              <dt>Sells</dt>
              <dd>{a.sells || "Not given"}</dd>
              <dt>Based in</dt>
              <dd>{a.location || "Not given"}</dd>
              <dt>Instagram/TikTok</dt>
              <dd>{a.social || "None"}</dd>
              <dt>WhatsApp</dt>
              <dd>{a.whatsapp || "None"}</dd>
              <dt>Paid into</dt>
              <dd>
                {a.bank} · {a.account_number} · {a.account_name}
              </dd>
              <dt>Products</dt>
              <dd>{a.products ? `${a.products} added` : "None yet"}</dd>
            </dl>
            {a.photos.length > 0 && (
              <div className="thumbs">
                {a.photos.map((ph) => (
                  <img key={ph} src={photoUrl(ph)} alt="" loading="lazy" />
                ))}
              </div>
            )}
            <div className="btns">
              <button
                className="btn small ghost"
                onClick={() =>
                  setModal({
                    kind: "message",
                    shop: { ...a, status: "pending" },
                    text: introMsg(a),
                  })
                }
              >
                Message
              </button>
              {idOf[a.id] === "verified" ? (
                <button
                  className="btn small"
                  onClick={() => setModal({ kind: "approve", shop: a })}
                >
                  Approve
                </button>
              ) : (
                <span className="note">Check their ID above first</span>
              )}
              <button
                className="btn small ghost"
                onClick={() => setModal({ kind: "reject", shop: a })}
              >
                Don't approve
              </button>
            </div>
          </section>
        ))}
      </div>
    </>
  );
}

// ---------- Verification: the ID photo against the bank account name (older requests may have a selfie too) ----------
function VerifyRow({ c, load, say }) {
  const [links, setLinks] = useState({});
  const [why, setWhy] = useState(null); // null, or the reason being typed
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    let on = true;
    verifyPhotoLinks([c.id_photo, c.selfie_photo]).then(
      (l) => on && setLinks(l),
    );
    return () => {
      on = false;
    };
  }, [c.id_photo, c.selfie_photo]);
  async function decide(ok) {
    setBusy(true);
    const { data, error } = await supabase.rpc("admin_verify_shop", {
      p_shop: c.id,
      p_ok: ok,
      p_note: ok ? null : why,
    });
    if (error) {
      setBusy(false);
      return say(errText(error));
    }
    await removeVerifyPhotos((data && data.photos) || []);
    say(ok ? `${c.name} is verified.` : `${c.name} was told why.`);
    load();
  }
  const pic = (p, label) => (
    <a
      className="v-pic"
      href={links[p] || undefined}
      target="_blank"
      rel="noopener"
    >
      {links[p] ? (
        <img src={links[p]} alt={label} />
      ) : (
        <span className="sub">{label}</span>
      )}
    </a>
  );
  return (
    <section className="panel app-row">
      <div>
        <h3 style={{ margin: 0 }}>Verify {c.name}</h3>
        <span className="sub">
          /{c.slug} · sent {dayOf(c.sent_at)} · {c.owner_email}
        </span>
      </div>
      <dl className="kv">
        <dt>Bank account name</dt>
        <dd>
          <strong>{c.account_name}</strong> · {c.bank}
        </dd>
        <dt>Name on ID (they typed)</dt>
        <dd>{c.id_name || "Not given"}</dd>
        <dt>Check</dt>
        <dd>the photo shows exactly these names</dd>
      </dl>
      <div className="v-pics">
        {pic(c.id_photo, "ID card")}
        {c.selfie_photo && pic(c.selfie_photo, "Selfie")}
      </div>
      {why !== null && (
        <input
          autoFocus
          placeholder="Why (the shop sees this)"
          value={why}
          maxLength={300}
          onChange={(e) => setWhy(e.target.value)}
        />
      )}
      <div className="btns">
        {why === null ? (
          <>
            <button
              className="btn small"
              disabled={busy}
              onClick={() => decide(true)}
            >
              Verify
            </button>
            <button
              className="btn small ghost"
              disabled={busy}
              onClick={() => setWhy("")}
            >
              Don't verify
            </button>
          </>
        ) : (
          <>
            <button
              className="btn small"
              disabled={busy || why.trim().length < 5}
              onClick={() => decide(false)}
            >
              Send reason
            </button>
            <button
              className="btn small ghost"
              disabled={busy}
              onClick={() => setWhy(null)}
            >
              Back
            </button>
          </>
        )}
      </div>
    </section>
  );
}
