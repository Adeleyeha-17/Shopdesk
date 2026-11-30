// Shop tab: get the verified tick. A photo of the owner's ID card; the name on it must match the bank account.
// ShopDesk checks it and decides; the photo is deleted after. No ID number is asked for, and no selfie.
import React, { useEffect, useRef, useState } from "react";
import { supabase } from "../lib/database.js";
import { errText } from "../lib/helpers.js";
import { shrinkPhoto, uploadVerifyPhoto } from "../lib/photos.js";
import { VerifiedTick } from "../shared/VerifiedTick.jsx";
import { VendorFrame } from "./VendorFrame.jsx";
import { signOut } from "../lib/alerts.js";

export function VerifyCard({ shop, reloadShop, say, title = "Get verified", sendLabel = "Send" }) {
  const [idPic, setIdPic] = useState(null); // { blob, url }
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const pick = useRef(null);
  const st = shop.verify_status || "none";
  useEffect(() => () => idPic && URL.revokeObjectURL(idPic.url), [idPic]);

  if (st === "verified")
    return (
      <section className="card v-done">
        <VerifiedTick size={22} />
        <strong>Verified</strong>
      </section>
    );
  if (st === "pending")
    return (
      <section className="card">
        <h2>Checking your shop</h2>
        <p className="sub">We’ll tell you in your ShopDesk chat.</p>
      </section>
    );

  async function chooseId(e) {
    const f = e.target.files && e.target.files[0];
    e.target.value = "";
    if (!f) return;
    try {
      const blob = await shrinkPhoto(f, 1600); // big enough to read the name
      setIdPic({ blob, url: URL.createObjectURL(blob) });
      setErr("");
    } catch (x) {
      setErr(x.message);
    }
  }
  async function send() {
    setBusy(true);
    setErr("");
    try {
      const a = await uploadVerifyPhoto(shop.id, "id", idPic.blob);
      const { error } = await supabase.rpc("submit_verification", {
        p_id_photo: a,
        p_selfie: null,
      });
      if (error) throw error;
      say("Sent");
      reloadShop();
    } catch (x) {
      setErr(errText(x));
    }
    setBusy(false);
  }

  return (
    <section className="card">
      <h2>{title}</h2>
      <p className="sub">
        Your ID must show{" "}
        <strong>{shop.account_name || "the name on your bank account"}</strong>, in
        any order
      </p>
      {st === "rejected" && shop.verify_note && (
        <p className="err">{shop.verify_note}</p>
      )}
      <div className="v-tiles">
        <button
          type="button"
          className={"v-tile" + (idPic ? " set" : "")}
          onClick={() => pick.current.click()}
        >
          {idPic ? (
            <img src={idPic.url} alt="" />
          ) : (
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <rect x="3" y="5" width="18" height="14" rx="2" />
              <circle cx="9" cy="11" r="2" />
              <path d="M6 16c.6-1.4 1.7-2 3-2s2.4.6 3 2M14 10h4M14 13h3" />
            </svg>
          )}
          <span>ID card</span>
        </button>
      </div>
      <input
        ref={pick}
        type="file"
        accept="image/*"
        hidden
        onChange={chooseId}
      />
      {err && <p className="err">{err}</p>}
      <button
        className="btn"
        disabled={!idPic || busy}
        onClick={send}
      >
        {busy ? "Sending…" : sendLabel}
      </button>
    </section>
  );
}

// A new shop, step 2 of 2: a photo of the owner's ID before the shop goes to ShopDesk for approval. Shown
// instead of the app until they are sent (and again if ShopDesk asks for new photos).
export function VerifyStep({ shop, reloadShop }) {
  return (
    <VendorFrame
      right={
        <button className="linkbtn" onClick={signOut}>
          Sign out
        </button>
      }
    >
      <div>
        <h2>Verify it’s you</h2>
        <p className="note">Step 2 of 2 · Then ShopDesk checks your shop, usually within a day.</p>
      </div>
      <VerifyCard
        shop={shop}
        reloadShop={reloadShop}
        say={() => {}}
        title="A photo of your ID"
        sendLabel="Send my shop for approval"
      />
    </VendorFrame>
  );
}
