// Shop tab: get the verified tick. A photo of the owner's ID card; the name on it must match the bank account.
// ShopDesk checks it and decides; the photo is deleted after. No ID number is asked for, and no selfie.
import React, { useEffect, useRef, useState } from "react";
import { supabase } from "../lib/database.js";
import { errText } from "../lib/helpers.js";
import { shrinkPhoto, uploadVerifyPhoto } from "../lib/photos.js";
import { VerifiedTick } from "../shared/VerifiedTick.jsx";
import { VendorFrame } from "./VendorFrame.jsx";
import { signOut } from "../lib/alerts.js";
import { ShopFields, checkShop, shopRow } from "./shopForm.jsx";

// the same names, spelt the same, none missing or extra; the order can differ (same_names in the database)
const nameKey = (t) =>
  String(t || "")
    .toUpperCase()
    .replace(/[^A-Z]+/g, " ")
    .trim()
    .split(/\s+/)
    .filter(Boolean)
    .sort()
    .join(" ");
export const sameNames = (a, b) => nameKey(a) !== "" && nameKey(a) === nameKey(b);

export function VerifyCard({ shop, reloadShop, say, title = "Get verified", sendLabel = "Send", onChangeBank }) {
  const [idName, setIdName] = useState("");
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
  const mismatch = idName.trim().length >= 3 && !sameNames(idName, shop.account_name);
  async function send() {
    if (!sameNames(idName, shop.account_name)) {
      setErr(`The name on your ID must be your bank account name, ${shop.account_name}. Use a bank account in the name on your ID.`);
      return;
    }
    setBusy(true);
    setErr("");
    try {
      const a = await uploadVerifyPhoto(shop.id, "id", idPic.blob);
      const { error } = await supabase.rpc("submit_verification", {
        p_id_photo: a,
        p_selfie: null,
        p_id_name: idName.trim(),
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
        <strong>{shop.account_name || "the name on your bank account"}</strong>
      </p>
      {st === "rejected" && shop.verify_note && (
        <p className="err">{shop.verify_note}</p>
      )}
      <div className="field">
        <label htmlFor="vName">Your full name, as on your ID</label>
        <input id="vName" value={idName} autoComplete="name" onChange={(e) => (setIdName(e.target.value), setErr(""))} />
      </div>
      {mismatch && (
        <p className="err">
          This isn’t your bank account name, {shop.account_name}. Use a bank account in the name on your ID.
          {onChangeBank && (
            <>
              {" "}
              <button type="button" className="linkbtn" onClick={onChangeBank}>
                Change bank account
              </button>
            </>
          )}
        </p>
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
        disabled={!idPic || !idName.trim() || mismatch || busy}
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
  // the bank account can be changed here, to one in the name on their ID
  const [edit, setEdit] = useState(null);
  const [err, setErr] = useState("");
  const [busy, setBusy] = useState(false);
  async function saveBank() {
    const bad = checkShop(edit);
    if (bad) return setErr(bad);
    setBusy(true);
    const { error } = await supabase.from("shops").update(shopRow(edit)).eq("id", shop.id);
    setBusy(false);
    if (error) return setErr(errText(error));
    setEdit(null);
    setErr("");
    reloadShop();
  }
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
      {edit ? (
        <>
          <section className="card">
            <ShopFields v={edit} set={setEdit} />
          </section>
          {err && <p className="err">{err}</p>}
          <div className="btns">
            <button className="btn" onClick={saveBank} disabled={busy}>
              {busy ? "Saving…" : "Save"}
            </button>
            <button className="linkbtn" onClick={() => (setEdit(null), setErr(""))}>
              Cancel
            </button>
          </div>
        </>
      ) : (
        <VerifyCard
          shop={shop}
          reloadShop={reloadShop}
          say={() => {}}
          title="A photo of your ID"
          sendLabel="Send my shop for approval"
          onChangeBank={() =>
            setEdit({
              name: shop.name || "",
              slug: shop.slug || "",
              slugTouched: true,
              bank: shop.bank || "OPay",
              account_number: shop.account_number || "",
              account_name: shop.account_name || "",
              whatsapp: shop.whatsapp || "",
              sells: shop.sells || "",
              location: shop.location || "",
              social: shop.social || "",
            })
          }
        />
      )}
    </VendorFrame>
  );
}
