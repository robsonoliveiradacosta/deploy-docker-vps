package com.deploydockervps.webhook;

import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.stereotype.Component;

/**
 * Configuracao do webhook de deploy. Valores vem do application.properties,
 * que por sua vez le variaveis de ambiente (.env):
 *   deploy.webhook.secret      <- GITHUB_WEBHOOK_SECRET
 *   deploy.webhook.trigger-dir <- DEPLOY_TRIGGER_DIR (default /deploy)
 */
@Component
@ConfigurationProperties(prefix = "deploy.webhook")
public class WebhookProperties {

    /** Segredo compartilhado com o GitHub Actions para validar a assinatura HMAC. */
    private String secret;

    /** Diretorio (volume) onde o arquivo-gatilho de deploy e gravado. */
    private String triggerDir = "/deploy";

    public String getSecret() {
        return secret;
    }

    public void setSecret(String secret) {
        this.secret = secret;
    }

    public String getTriggerDir() {
        return triggerDir;
    }

    public void setTriggerDir(String triggerDir) {
        this.triggerDir = triggerDir;
    }
}
