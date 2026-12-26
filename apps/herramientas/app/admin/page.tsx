import type { Metadata } from 'next';
import AdminApp from './admin-app';

export const metadata: Metadata = {
  title: 'Administración | CuantoEs Herramientas',
  robots: { index: false, follow: false, noarchive: true },
};

export default function AdminPage() {
  return <AdminApp />;
}
