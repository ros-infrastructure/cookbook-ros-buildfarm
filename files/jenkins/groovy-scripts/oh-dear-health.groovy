import groovy.json.JsonOutput
import hudson.model.Computer
import hudson.model.UnprotectedRootAction
import hudson.security.ACL
import hudson.security.ACLContext
import java.time.Instant
import java.util.logging.Level
import java.util.logging.Logger
import jenkins.model.Jenkins
import org.kohsuke.stapler.StaplerResponse2
import org.kohsuke.stapler.verb.GET

final String ENDPOINT_URL = 'oh-dear-health'

class OhDearHealthAction implements UnprotectedRootAction {
    private static final Logger LOGGER = Logger.getLogger('oh-dear-health')

    // Keep fields private final so Groovy does not generate public getters that Stapler could expose.
    private final String urlName
    private final double warnOfflineRatio
    private final double failOfflineRatio

    OhDearHealthAction(String urlName, double warnOfflineRatio = 0.1d, double failOfflineRatio = 0.25d) {
        this.urlName = urlName
        this.warnOfflineRatio = warnOfflineRatio
        this.failOfflineRatio = failOfflineRatio
    }

    @Override String getIconFileName() { return null }
    @Override String getDisplayName() { return null }
    @Override String getUrlName() { return urlName }

    @GET
    void doIndex(StaplerResponse2 rsp) {
        List<Map<String, Object>> checkResults = []
        ACLContext ctx = ACL.as2(ACL.SYSTEM2)
        try {
            checkResults << runCheck('JenkinsWorkers', 'Jenkins workers') { checkWorkers() }
            checkResults << runCheck('ShutdownMode', 'Shutdown mode') { checkShutdownMode() }
        } finally {
            ctx.close()
        }

        rsp.status = StaplerResponse2.SC_OK
        rsp.contentType = 'application/json;charset=UTF-8'
        rsp.writer.withCloseable { w ->
            w.write(JsonOutput.toJson([
                finishedAt  : Instant.now().epochSecond,
                checkResults: checkResults,
            ]))
        }
    }

    private Map<String, Object> runCheck(String name, String label, Closure<Map<String, Object>> fn) {
        try {
            return [name: name, label: label] + fn.call()
        } catch (Throwable t) {
            LOGGER.log(Level.WARNING, "Oh Dear health check '${name}' crashed".toString(), t)
            return [
                name               : name,
                label              : label,
                status             : 'crashed',
                shortSummary       : 'Crashed',
                notificationMessage: 'Health check crashed.',
                meta               : [:],
            ]
        }
    }

    private Map<String, Object> checkWorkers() {
        Jenkins jenkins = Jenkins.get()
        // Exclude the built-in controller node from the worker ratio so it cannot mask a
        // full worker outage, but still check it separately when it has executors configured.
        Computer builtIn = jenkins.toComputer()
        boolean hasBuiltIn = builtIn != null || jenkins.numExecutors > 0
        boolean builtInOffline = hasBuiltIn && (builtIn == null || builtIn.isOffline())
        List<Computer> workers = jenkins.computers.findAll { !(it instanceof Jenkins.MasterComputer) }

        int total = workers.size()
        if (total == 0) {
            Map<String, Object> meta = [online: 0, offline: 0]
            if (hasBuiltIn) {
                meta.built_in_online = !builtInOffline
            }
            return [
                status             : 'failed',
                shortSummary       : builtInOffline ? '0 workers (built-in offline)' : '0 workers',
                notificationMessage: builtInOffline
                    ? 'No Jenkins worker nodes are registered, and the built-in node is offline.'
                    : 'No Jenkins worker nodes are registered.',
                meta               : meta,
            ]
        }

        int offlineCount = workers.count { it.isOffline() }
        int onlineCount = total - offlineCount
        double offlineRatio = offlineCount / (double) total

        String status
        String message
        if (offlineCount == total) {
            status = 'failed'
            message = builtInOffline
                ? "All ${total} Jenkins workers and the built-in node are offline."
                : "All ${total} Jenkins workers are offline."
        } else if (offlineRatio > failOfflineRatio) {
            status = 'failed'
            long offlinePct = Math.round(offlineRatio * 100)
            message = builtInOffline
                ? "${offlineCount} of ${total} Jenkins workers (${offlinePct}%) and the built-in node are offline."
                : "${offlineCount} of ${total} Jenkins workers (${offlinePct}%) are offline."
        } else if (builtInOffline) {
            status = 'failed'
            message = "The built-in Jenkins node is offline (${onlineCount} of ${total} workers are online)."
        } else if (offlineRatio > warnOfflineRatio) {
            status = 'warning'
            long offlinePct = Math.round(offlineRatio * 100)
            message = "${offlineCount} of ${total} Jenkins workers (${offlinePct}%) are offline."
        } else {
            status = 'ok'
            message = "${onlineCount} of ${total} Jenkins workers are online."
        }

        Map<String, Object> meta = [
            online : onlineCount,
            offline: offlineCount,
        ]
        if (hasBuiltIn) {
            meta.built_in_online = !builtInOffline
        }

        return [
            status             : status,
            shortSummary       : builtInOffline
                ? "${onlineCount}/${total} online (built-in offline)"
                : "${onlineCount}/${total} online",
            notificationMessage: message,
            meta               : meta,
        ]
    }

    private Map<String, Object> checkShutdownMode() {
        Jenkins jenkins = Jenkins.get()
        boolean quietingDown = jenkins.isQuietingDown()
        String reason = quietingDown ? jenkins.getQuietDownReason()?.trim() : null

        Map<String, Object> meta = [quieting_down: quietingDown]
        if (reason) {
            meta.reason = reason
        }

        String notificationMessage
        if (!quietingDown) {
            notificationMessage = 'Jenkins is not in shutdown mode.'
        } else if (reason) {
            notificationMessage = "Jenkins is in shutdown mode: ${reason}"
        } else {
            notificationMessage = 'Jenkins is in shutdown mode.'
        }

        return [
            status             : quietingDown ? 'failed' : 'ok',
            shortSummary       : quietingDown ? 'Shutting down' : 'Normal',
            notificationMessage: notificationMessage,
            meta               : meta,
        ]
    }
}

def jenkins = Jenkins.get()
jenkins.actions.removeAll(jenkins.actions.findAll { it.urlName == ENDPOINT_URL })
jenkins.actions.add(new OhDearHealthAction(ENDPOINT_URL))
Logger.getLogger('oh-dear-health').info("Registered Oh Dear application health endpoint at /${ENDPOINT_URL}".toString())
