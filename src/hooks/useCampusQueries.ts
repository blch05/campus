import { useQuery } from '@tanstack/react-query';
import { isSupabaseConfigured, supabase } from '../lib/supabase';
import type { Alumno, Clase, Entrega, Examen } from '../types/database';

export function useClasesQuery(enabled = true) {
  return useQuery({
    queryKey: ['supabase', 'clases'],
    enabled: isSupabaseConfigured && enabled,
    queryFn: async () => {
      const { data, error } = await supabase!
        .from('clases')
        .select('*')
        .order('fase', { ascending: true })
        .order('numero', { ascending: true });
      if (error) throw error;
      return (data ?? []) as Clase[];
    },
  });
}

export function useAlumnosQuery(enabled = true) {
  return useQuery({
    queryKey: ['supabase', 'alumnos'],
    enabled: isSupabaseConfigured && enabled,
    queryFn: async () => {
      const { data, error } = await supabase!
        .from('alumnos')
        .select('*')
        .order('created_at', { ascending: true });
      if (error) throw error;
      return (data ?? []) as Alumno[];
    },
  });
}

export function useEntregasQuery(enabled = true) {
  return useQuery({
    queryKey: ['supabase', 'entregas'],
    enabled: isSupabaseConfigured && enabled,
    queryFn: async () => {
      const { data, error } = await supabase!
        .from('entregas')
        .select('*')
        .order('clase_numero', { ascending: true });
      if (error) throw error;
      return (data ?? []) as Entrega[];
    },
  });
}

export function useExamenesQuery(enabled = true) {
  return useQuery({
    queryKey: ['supabase', 'examenes'],
    enabled: isSupabaseConfigured && enabled,
    queryFn: async () => {
      const { data, error } = await supabase!
        .from('examenes')
        .select('*')
        .order('hito', { ascending: true });
      if (error) throw error;
      return (data ?? []) as Examen[];
    },
  });
}
