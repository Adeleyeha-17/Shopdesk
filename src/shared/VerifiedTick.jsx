// The verified tick beside a shop's name.
import React from "react";

export function VerifiedTick({ size = 18 }) {
  return (
    <svg
      className="v-tick"
      width={size}
      height={size}
      viewBox="0 0 24 24"
      role="img"
      aria-label="Verified"
    >
      <path d="M12 2l2.4 1.8 3-.2 1 2.8 2.6 1.6-.8 2.9.8 2.9-2.6 1.6-1 2.8-3-.2L12 22l-2.4-1.8-3 .2-1-2.8-2.6-1.6.8-2.9-.8-2.9 2.6-1.6 1-2.8 3 .2z" />
      <path className="v-tick-mark" d="M8 12.2l2.7 2.7L16.2 9.4" />
    </svg>
  );
}
