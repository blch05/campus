import type { Clase } from '../types/database';

/**
 * Extrae el nombre corto directamente desde `clase.titulo` usando la convención
 * `Etiqueta corta — Descripción` (ej. "Clase 0B — Lectura..." -> "Clase 0B",
 * "Semana 1 — TypeScript..." -> "Semana 1"). Sin hardcodear números de clase.
 */
export function getClaseShortLabel(clase: Pick<Clase, 'titulo'>): string {
  const short = clase.titulo.split(/\s*[—–]\s*/)[0]?.trim();
  return short || clase.titulo.trim();
}

/**
 * Código compacto (2-3 caracteres) para el sidebar colapsado y tablas,
 * derivado del título corto de la clase (ej. "Clase 0" -> "00", "Clase 0B" -> "0B",
 * "Semana 3" -> "03").
 */
export function getClaseShortCode(clase: Pick<Clase, 'numero' | 'titulo'>): string {
  const short = getClaseShortLabel(clase);
  const match = short.match(/(\d+[A-Za-z]?)$/);
  if (match) {
    const token = match[1].toUpperCase();
    return /^\d$/.test(token) ? `0${token}` : token;
  }
  return String(clase.numero).padStart(2, '0');
}

/**
 * Resuelve la etiqueta legible de una clase a partir de `clase_numero` cruzando
 * con la lista de clases cargada desde Supabase.
 */
export function getClaseLabelByNumero(clases: Clase[], claseNumero: number): string {
  const found = clases.find((c) => c.numero === claseNumero);
  if (found) return getClaseShortLabel(found);
  return claseNumero === 0 ? 'Clase 0' : `Clase #${claseNumero}`;
}
