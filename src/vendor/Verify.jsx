// Shop tab: get the verified tick. A photo of the owner's ID card (the name must match the bank account) and a selfie
// taken live with the camera. ShopDesk compares them and decides; the photos are deleted after. No ID number is asked for.
import React, { useEffect, useRef, useState } from "react";
import { supabase } from "../lib/database.js";
import { errText } from "../lib/helpers.js";
import { shrinkPhoto, uploadVerifyPhoto } from "../lib/photos.js";
import { VerifiedTick } from "../shared/VerifiedTick.jsx";

// the front camera, live: no picking a saved photo
function Selfie({ onTake, onClose }) {
  const video = useRef(null);
  const [err, setErr] = useState("");
  useEffect(() => {
    let stream = null;
    let on = true;
    const media = navigator.mediaDevices;
    if (!media || !media.getUserMedia) {
      setErr(
        "This browser can’t open the camera. Try Chrome or Safari on your phone.",
      );
      return undefined;
    }
    media
      .getUserMedia({
        video: { facingMode: "user", width: { ideal: 1280 } },
        audio: false,
      })
      .then((s) => {
        if (!on) return s.getTracks().forEach((t) => t.stop());
        stream = s;
        if (video.current) video.current.srcObject = s;
      })
      .catch(() => on && setErr("Allow the camera to take your selfie."));
    return () => {
      on = false;
      if (stream) stream.getTracks().forEach((t) => t.stop());
    };
  }, []);
  function snap() {
    const v = video.current;
    if (!v || !v.videoWidth) return;
    const k = Math.min(1, 1000 / Math.max(v.videoWidth, v.videoHeight));
    const c = document.createElement("canvas");
    c.width = Math.round(v.videoWidth * k);
    c.height = Math.round(v.videoHeight * k);
    const g = c.getContext("2d");
    g.translate(c.width, 0); // saved the way they saw it in the mirror
    g.scale(-1, 1);
    g.drawImage(v, 0, 0, c.width, c.height);
    c.toBlob((b) => b && onTake(b), "image/jpeg", 0.85);
  }
  return (
    <div className="v-cam" role="dialog" aria-label="Take a selfie">
      {err ? (
        <p className="v-cam-err">{err}</p>
      ) : (
        <video ref={video} autoPlay playsInline muted />
      )}
      <div className="v-cam-bar">
        <button type="button" className="btn ghost" onClick={onClose}>
          Cancel
        </button>
        {!err && (
          <button
            type="button"
            className="v-shutter"
            onClick={snap}
            aria-label="Take photo"
          >
            <span />
          </button>
        )}
      </div>
    </div>
  );
}

export function VerifyCard({ shop, reloadShop, say }) {
  const [idPic, setIdPic] = useState(null); // { blob, url }
  const [selfie, setSelfie] = useState(null);
  const [cam, setCam] = useState(false);
  const [busy, setBusy] = useState(false);
  const [err, setErr] = useState("");
  const pick = useRef(null);
  const st = shop.verify_status || "none";
  useEffect(() => () => idPic && URL.revokeObjectURL(idPic.url), [idPic]);
  useEffect(() => () => selfie && URL.revokeObjectURL(selfie.url), [selfie]);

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
      const b = await uploadVerifyPhoto(shop.id, "me", selfie.blob);
      const { error } = await supabase.rpc("submit_verification", {
        p_id_photo: a,
        p_selfie: b,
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
      <h2>Get verified</h2>
      <p className="sub">
        Your ID must show{" "}
        <strong>{shop.account_name || "the name on your bank account"}</strong>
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
        <button
          type="button"
          className={"v-tile" + (selfie ? " set" : "")}
          onClick={() => setCam(true)}
        >
          {selfie ? (
            <img src={selfie.url} alt="" />
          ) : (
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <circle cx="12" cy="9" r="4" />
              <path d="M4.5 20c1.2-3.4 4-5 7.5-5s6.3 1.6 7.5 5" />
            </svg>
          )}
          <span>Selfie</span>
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
        disabled={!idPic || !selfie || busy}
        onClick={send}
      >
        {busy ? "Sending…" : "Send"}
      </button>
      {cam && (
        <Selfie
          onClose={() => setCam(false)}
          onTake={(blob) => {
            setSelfie({ blob, url: URL.createObjectURL(blob) });
            setCam(false);
          }}
        />
      )}
    </section>
  );
}
