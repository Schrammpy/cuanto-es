import type { Metadata } from 'next';
import RecoveryForm from './recovery-form';

export const metadata: Metadata = {
  title: 'Recuperar contraseña | CuantoEs Escolar',
  robots: { index: false, follow: false, noarchive: true },
};

export default function RecoveryPage() {
  return <RecoveryForm />;
}
