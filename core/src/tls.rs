use rustls::pki_types::CertificateDer;
use std::io;
use std::sync::Arc;
use tokio_tungstenite::Connector;

pub(crate) fn additional_roots() -> io::Result<Vec<CertificateDer<'static>>> {
    let Some(path) = std::env::var_os("P2PREMOTE_CA_CERT") else {
        return Ok(Vec::new());
    };
    let bytes = std::fs::read(path)?;
    let certificates =
        rustls_pemfile::certs(&mut bytes.as_slice()).collect::<io::Result<Vec<_>>>()?;
    if certificates.is_empty() {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "P2PREMOTE_CA_CERT contains no PEM certificates",
        ));
    }
    Ok(certificates)
}

pub(crate) fn websocket_connector() -> io::Result<Option<Connector>> {
    let certificates = additional_roots()?;
    if certificates.is_empty() {
        return Ok(None);
    }
    let mut roots = rustls::RootCertStore::empty();
    roots.extend(webpki_roots::TLS_SERVER_ROOTS.iter().cloned());
    for cert in certificates {
        roots
            .add(cert)
            .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?;
    }
    let config = rustls::ClientConfig::builder_with_provider(Arc::new(
        rustls::crypto::ring::default_provider(),
    ))
    .with_safe_default_protocol_versions()
    .map_err(|error| io::Error::new(io::ErrorKind::InvalidData, error))?
    .with_root_certificates(roots)
    .with_no_client_auth();
    Ok(Some(Connector::Rustls(Arc::new(config))))
}
