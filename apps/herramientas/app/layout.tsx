import type { Metadata } from 'next';
import type { ReactNode } from 'react';
import './globals.css';

export const metadata: Metadata = {
  title: 'CuantoEs Escolar | Herramientas',
  description: 'Control de mensualidades del transporte escolar.',
  robots: { index: false, follow: false, noarchive: true },
};
export default function Layout({ children }: { children: ReactNode }) {
  return <html lang="es-PY"><body>{children}</body></html>;
}
