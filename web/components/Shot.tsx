import Image, { type ImageProps } from "next/image";

/** Each screen's own corners, measured in its capture, so they hold at any size. The Mac's are rounder than its window's (the owner, 2026-12-22). */
export const corners = { mac: "rounded-[1.77%/3.05%]", pad: "rounded-[2.52%/3.66%]", phone: "rounded-[15.5%/7.13%]" };

/** A real capture, shown as the screen it was taken on. */
export function Shot({ on, className = "", ...image }: { on: keyof typeof corners } & ImageProps) {
  return <Image quality={90} {...image} className={`block h-auto w-full ring-1 ring-edge ${corners[on]} ${className}`} />;
}

/**
 * A real capture in a phone's body. Percentages of the body's width: 0.8 of metal, 2.6 of black, then the screen, with corners
 * that share one centre. No Dynamic Island and no buttons: Apple doesn't let a drawn device have what only an iPhone has
 * (developer.apple.com/app-store/marketing/guidelines, Unauthorized Uses).
 */
export function Phone({ className = "", ...image }: { className?: string } & Omit<ImageProps, "className">) {
  return (
    <div className={`flow-root aspect-[1000/2094] w-full rounded-[17.85%/8.52%] bg-[#3a3d42] ${className}`}>
      <div className="m-[0.8%] rounded-[17.33%/8.2%] bg-black p-[2.6%]">
        <Image quality={90} {...image} className={`block h-auto w-full ${corners.phone}`} />
      </div>
    </div>
  );
}
