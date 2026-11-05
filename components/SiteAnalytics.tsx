"use client";

import Script from "next/script";
import { Analytics } from "@vercel/analytics/react";

// Propiedad GA4 existente de CuantoEs. No crear ni cambiar la propiedad.
const GA_ID = "G-VNDCH7QL6Q";

function isCalificaPath(pathname: string): boolean {
  return (
    pathname === "/califica" ||
    pathname.startsWith("/califica/") ||
    pathname === "/admin/califica" ||
    pathname.startsWith("/admin/califica/")
  );
}

export default function SiteAnalytics() {
  return (
    <>
      {/*
        Restaurar la etiqueta GA4 estandar.
        Los comandos se guardan como `arguments`, no como arrays construidos
        manualmente. `config` emite el page_view inicial automaticamente.
        Para navegacion SPA, habilitar medicion mejorada de cambios de historial
        en el flujo web de GA4.

        Durante esta recuperacion, GA4 mide tambien las rutas Califica;
        se pueden excluir en los informes por la dimension de ruta.
      */}
      <Script id="cuantoes-ga4-init" strategy="afterInteractive">
        {`
          window.dataLayer = window.dataLayer || [];
          window.gtag = function () {
            window.dataLayer.push(arguments);
          };
          window.gtag('js', new Date());
          window.gtag('config', '${GA_ID}');
        `}
      </Script>
      <Script
        id="cuantoes-ga4-script"
        src={`https://www.googletagmanager.com/gtag/js?id=${GA_ID}`}
        strategy="afterInteractive"
      />

      {/* Vercel Analytics: comportamiento original intacto. */}
      <Analytics
        beforeSend={(event) => {
          try {
            const path = new URL(event.url, "https://www.cuantoes.com.py").pathname;
            return isCalificaPath(path) ? null : event;
          } catch {
            // Ante una URL no interpretable, no enviar datos ambiguos.
            return null;
          }
        }}
      />
    </>
  );
}
