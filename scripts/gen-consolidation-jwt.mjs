#!/usr/bin/env node
/**
 * Genera un JWT de larga duración para el rol consolidation_job.
 *
 * Uso:
 *   SUPABASE_JWT_SECRET=<secret> node scripts/gen-consolidation-jwt.mjs
 *
 * El secret está en Supabase Dashboard → Settings → API → JWT Secret.
 * El JWT resultante va en SUPABASE_CONSOLIDATION_JWT (GitHub Secrets).
 */

import jwt from "jsonwebtoken";

const secret = process.env.SUPABASE_JWT_SECRET;
if (!secret) {
  console.error("Error: falta SUPABASE_JWT_SECRET");
  process.exit(1);
}

const payload = {
  iss: "supabase",
  role: "consolidation_job",
};

// Sin expiración: mismo patrón que los JWTs de máquina de Supabase.
// Si preferís rotación, reemplazá con: expiresIn: "1y"
const token = jwt.sign(payload, secret, { algorithm: "HS256" });

console.log(token);
