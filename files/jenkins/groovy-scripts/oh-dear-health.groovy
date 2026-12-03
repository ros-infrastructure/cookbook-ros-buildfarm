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

    OhDearHealthAction(String urlName, double warnOfflineRatio = 0.25d) {
        this.urlName = urlName
        this.warnOfflineRatio = warnOfflineRatio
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
        // Exclude the built-in controller node; remove this filter if you run builds on it.
        List<Computer> workers = Jenkins.get().computers.findAll { !(it instanceof Jenkins.MasterComputer) }

        int total = workers.size()
        if (total == 0) {
            return [
                status             : 'warning',
                shortSummary       : '0 workers',
                notificationMessage: 'No Jenkins worker nodes are registered.',
                meta               : [online: 0, offline: 0],
            ]
        }

        int offlineCount = workers.count { it.isOffline() }
        int onlineCount = total - offlineCount
        double offlineRatio = offlineCount / (double) total

        String status
        String message
        if (offlineCount == total) {
            status = 'failed'
            message = "All ${total} Jenkins workers are offline."
        } else if (offlineRatio > warnOfflineRatio) {
            status = 'warning'
            message = "${offlineCount} of ${total} Jenkins workers (${Math.round(offlineRatio * 100)}%) are offline."
        } else {
            status = 'ok'
            message = "${onlineCount} of ${total} Jenkins workers are online."
        }

        return [
            status             : status,
            shortSummary       : "${onlineCount}/${total} online",
            notificationMessage: message,
            meta               : [
                online : onlineCount,
                offline: offlineCount,
            ],
        ]
    }

    private Map<String, Object> checkShutdownMode() {
        boolean quietingDown = Jenkins.get().isQuietingDown()

        return [
            status             : quietingDown ? 'warning' : 'ok',
            shortSummary       : quietingDown ? 'Shutting down' : 'Normal',
            notificationMessage: quietingDown ? 'Jenkins is in shutdown mode.' : 'Jenkins is not in shutdown mode.',
            meta               : [quieting_down: quietingDown],
        ]
    }
}

def jenkins = Jenkins.get()
jenkins.actions.removeAll(jenkins.actions.findAll { it.urlName == ENDPOINT_URL })
jenkins.actions.add(new OhDearHealthAction(ENDPOINT_URL))
Logger.getLogger('oh-dear-health').info("Registered Oh Dear application health endpoint at /${ENDPOINT_URL}".toString())
