package com.deploydockervps.webhook;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.security.MessageDigest;
import java.time.Instant;
import java.util.HexFormat;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestHeader;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

/**
 * Recebe o webhook disparado pelo GitHub Actions apos publicar a imagem no GHCR.
 * Valida a assinatura HMAC-SHA256 (header X-Hub-Signature-256) e, se valida,
 * grava um arquivo-gatilho. Um watcher systemd no host (scripts/watcher) observa
 * esse arquivo e executa o deploy (docker compose pull && up -d).
 */
@RestController
@RequestMapping("/webhook")
public class GithubWebhookController {

    private static final Logger log = LoggerFactory.getLogger(GithubWebhookController.class);
    private static final String SIGNATURE_PREFIX = "sha256=";

    private final WebhookProperties props;

    public GithubWebhookController(WebhookProperties props) {
        this.props = props;
    }

    @PostMapping("/github")
    public ResponseEntity<String> handle(
            @RequestHeader(value = "X-Hub-Signature-256", required = false) String signature,
            @RequestHeader(value = "X-GitHub-Event", required = false) String event,
            @RequestBody(required = false) byte[] payload) {

        byte[] body = payload != null ? payload : new byte[0];

        if (!isSignatureValid(signature, body)) {
            log.warn("Webhook recebido com assinatura invalida (event={})", event);
            return ResponseEntity.status(HttpStatus.UNAUTHORIZED).body("invalid signature");
        }

        // O GitHub envia um evento 'ping' ao cadastrar o webhook nativamente.
        if ("ping".equals(event)) {
            return ResponseEntity.ok("pong");
        }

        try {
            writeTrigger(event);
        } catch (Exception e) {
            log.error("Falha ao gravar o gatilho de deploy", e);
            return ResponseEntity.status(HttpStatus.INTERNAL_SERVER_ERROR).body("trigger failed");
        }

        log.info("Webhook valido (event={}) - deploy enfileirado", event);
        return ResponseEntity.accepted().body("deploy queued");
    }

    /** Compara a assinatura recebida com o HMAC-SHA256 calculado, em tempo constante. */
    private boolean isSignatureValid(String signature, byte[] body) {
        if (signature == null || !signature.startsWith(SIGNATURE_PREFIX)) {
            return false;
        }
        String secret = props.getSecret();
        if (secret == null || secret.isBlank()) {
            log.error("deploy.webhook.secret (GITHUB_WEBHOOK_SECRET) nao configurado");
            return false;
        }
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(secret.getBytes(StandardCharsets.UTF_8), "HmacSHA256"));
            String expected = SIGNATURE_PREFIX + HexFormat.of().formatHex(mac.doFinal(body));
            return MessageDigest.isEqual(
                    expected.getBytes(StandardCharsets.UTF_8),
                    signature.getBytes(StandardCharsets.UTF_8));
        } catch (Exception e) {
            log.error("Erro ao validar a assinatura do webhook", e);
            return false;
        }
    }

    /** Sobrescreve o arquivo-gatilho, o que dispara o inotify do watcher no host. */
    private void writeTrigger(String event) throws Exception {
        Path dir = Path.of(props.getTriggerDir());
        Files.createDirectories(dir);
        Path trigger = dir.resolve("deploy.trigger");
        String content = Instant.now() + " " + (event == null ? "push" : event) + System.lineSeparator();
        Files.writeString(trigger, content,
                StandardOpenOption.CREATE, StandardOpenOption.WRITE, StandardOpenOption.TRUNCATE_EXISTING);
    }
}
