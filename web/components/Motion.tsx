"use client";

import { LazyMotion, domAnimation } from "motion/react";

/** Framer Motion's smaller bundle for the whole site: use `m.div`, not `motion.div`. */
export function Motion({ children }: { children: React.ReactNode }) {
  return <LazyMotion features={domAnimation} strict>{children}</LazyMotion>;
}
