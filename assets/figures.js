/* Suspect portraits: anonymised, backlit silhouettes in the style of a protected-witness photograph.
   No drawn features: realistic outlines, soft focus, a blurred rim of backlight and film grain.
   viewBox 0 0 100 100, figure stands on the bottom edge. Ids are prefixed per figure. */
(function () {
  const HEAD = "M50 25.6C43 25.6 39.4 31.4 39.6 38.4C39.7 41.8 40 44.4 40.6 46.6C41.5 50.2 43.6 53.6 46.4 55.6C47.8 56.6 49 57 50 57C51 57 52.2 56.6 53.6 55.6C56.4 53.6 58.5 50.2 59.4 46.6C60 44.4 60.3 41.8 60.4 38.4C60.6 31.4 57 25.6 50 25.6Z";
  const EARS = "M40.4 40.2C38.6 39.6 37.8 41.4 38.2 43.6C38.6 46 39.6 47.4 41 47.2ZM59.6 40.2C61.4 39.6 62.2 41.4 61.8 43.6C61.4 46 60.4 47.4 59 47.2Z";
  const NECK = "M44.2 50.5C44.4 54.6 44 57.6 43 60H57C56 57.6 55.6 54.6 55.8 50.5Z";
  const TORSO_M = "M9 100C9.4 89 11.6 81 17 76.6C22 72.6 29.6 70.4 36.4 68C40.6 66.6 42.6 63.6 43 59.4H57C57.4 63.6 59.4 66.6 63.6 68C70.4 70.4 78 72.6 83 76.6C88.4 81 90.6 89 91 100Z";
  const TORSO_F = "M14 100C14.4 90 16.6 82.4 21.6 78.4C26.2 74.8 32.6 73 38.6 71C42 69.8 43.8 67 44.2 63.4H55.8C56.2 67 58 69.8 61.4 71C67.4 73 73.8 74.8 78.4 78.4C83.4 82.4 85.6 90 86 100Z";

  const FIGS = [
    { k: "fa", parts: [TORSO_M, NECK, EARS, HEAD,
        /* fedora brim + crown */ "M27.6 35.6C31.8 33.6 40.4 32.6 50 32.6C59.6 32.6 68.2 33.6 72.4 35.6C69.8 37.2 60.6 38 50 38C39.4 38 30.2 37.2 27.6 35.6Z",
        "M38.4 34.4C38 27 39.6 21.2 44 19.9C46.4 19.3 48.2 20.8 50 20.8C51.8 20.8 53.6 19.3 56 19.9C60.4 21.2 62 27 61.6 34.4Z"] },
    { k: "fb", parts: [TORSO_M,
        /* hood falling into the shoulders */ "M31.4 73C30.6 63 31.4 53 33 45C34.8 33.4 40.4 22.4 50 21.4C59.6 22.4 65.2 33.4 67 45C68.6 53 69.4 63 68.6 73C63 75 56.6 75.8 50 75.8C43.4 75.8 37 75 31.4 73Z"],
      inner: '<path d="M40.4 58C38.8 48.6 40.6 37.4 45.4 33C46.8 31.8 48.4 31.2 50 31.2C51.6 31.2 53.2 31.8 54.6 33C59.4 37.4 61.2 48.6 59.6 58C57.4 61.4 53.8 62.8 50 62.8C46.2 62.8 42.6 61.4 40.4 58Z" fill="#000" opacity=".38" filter="url(#fbglow)"/>' },
    { k: "fc", parts: [TORSO_F, "M44.2 55H55.8L56.2 66.6C54 67.6 46 67.6 43.8 66.6Z", HEAD,
        /* bob haircut */ "M37.4 50.6C36.2 42.4 36.4 34.2 39.8 29.4C42.4 25.8 45.8 24 50 24C54.2 24 57.6 25.8 60.2 29.4C63.6 34.2 63.8 42.4 62.6 50.6C62.2 54 61.2 56.4 59.6 57.2C58 58 56.6 57.4 55.8 56.4H44.2C43.4 57.4 42 58 40.4 57.2C38.8 56.4 37.8 54 37.4 50.6Z"] },
  ];

  const svg = ({ k, parts, inner = "" }, seed) => {
    const shapes = parts.map(d => `<path d="${d}"/>`).join("");
    return `<svg viewBox="0 0 100 100" class="fig" aria-hidden="true"><defs>
      <linearGradient id="${k}f" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#25221f"/><stop offset=".5" stop-color="#171513"/><stop offset="1" stop-color="#0b0a09"/></linearGradient>
      <radialGradient id="${k}l" cx=".3" cy=".25" r=".7"><stop offset="0" stop-color="#4a453f" stop-opacity=".55"/><stop offset="1" stop-color="#4a453f" stop-opacity="0"/></radialGradient>
      <linearGradient id="${k}r" x1="0" y1="0" x2="1" y2=".25"><stop offset="0" stop-color="#F4EFE6" stop-opacity=".75"/><stop offset=".38" stop-color="#F4EFE6" stop-opacity=".12"/><stop offset=".6" stop-color="#F4EFE6" stop-opacity="0"/></linearGradient>
      <clipPath id="${k}c">${shapes}</clipPath>
      <filter id="${k}soft" x="-5%" y="-5%" width="110%" height="110%"><feGaussianBlur stdDeviation=".42"/></filter>
      <filter id="${k}glow" x="-10%" y="-10%" width="120%" height="120%"><feGaussianBlur stdDeviation="1.1"/></filter>
      <filter id="${k}g" x="0" y="0" width="100%" height="100%"><feTurbulence type="fractalNoise" baseFrequency="1.7" numOctaves="2" seed="${seed}" result="n"/>
        <feColorMatrix in="n" type="matrix" values="0 0 0 0 .95  0 0 0 0 .93  0 0 0 0 .9  0 0 0 .9 -.32"/></filter>
      <radialGradient id="${k}sh" cx=".5" cy=".5" r=".5"><stop offset="0" stop-color="#000" stop-opacity=".28"/><stop offset="1" stop-color="#000" stop-opacity="0"/></radialGradient>
    </defs>
    <ellipse cx="50" cy="100" rx="46" ry="4" fill="url(#${k}sh)"/>
    <g filter="url(#${k}soft)">
      <g fill="url(#${k}f)">${shapes}</g>
      <g clip-path="url(#${k}c)">
        <rect width="100" height="100" fill="url(#${k}l)"/>${inner}
        <g fill="none" stroke="url(#${k}r)" stroke-width="3.2" filter="url(#${k}glow)">${shapes}</g>
        <rect width="100" height="100" filter="url(#${k}g)" opacity=".26"/>
      </g>
    </g></svg>`;
  };

  window.FIGURES = FIGS.map((f, i) => svg(f, i * 7 + 3));
})();
