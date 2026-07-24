import { LightningElement, wire } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import claimSandbox from '@salesforce/apex/SandboxManagerClaimController.claimSandbox';
import getTemplateOptions from '@salesforce/apex/SandboxManagerClaimController.getTemplateOptions';

/**
 * UI entry point for users who do not use the Salesforce CLI.
 *
 * This component intentionally does not update Sandbox_Instance__c directly.
 * It calls SandboxManagerClaimController, which delegates to SandboxManagerService, so
 * the GUI path enforces the same claim limits, row locking, lifecycle state
 * updates, and reconciliation scheduling as the CLI path.
 */
export default class SandboxManagerClaim extends LightningElement {
    templateName;
    purpose = '';
    description = '';
    force = false;
    templateOptions = [];
    isBusy = false;
    claimedSandboxName;
    capacityWarning;

    @wire(getTemplateOptions)
    wiredTemplateOptions({ data, error }) {
        if (data) {
            this.templateOptions = data.map((option) => ({
                label: `${option.label} (${option.availableCount} available, ${option.creatingCount} creating)`,
                value: option.value,
            }));
            if (!this.templateName && this.templateOptions.length === 1) {
                this.templateName = this.templateOptions[0].value;
            }
        } else if (error) {
            this.showError(error);
        }
    }

    get isClaimDisabled() {
        return this.isBusy || !this.templateName || !this.purpose.trim();
    }

    handleTemplateChange(event) {
        this.templateName = event.detail.value;
        this.claimedSandboxName = undefined;
    }

    handlePurposeChange(event) {
        this.purpose = event.detail.value;
        this.claimedSandboxName = undefined;
    }

    handleDescriptionChange(event) {
        this.description = event.detail.value;
        this.claimedSandboxName = undefined;
    }

    handleForceChange(event) {
        this.force = event.target.checked;
        this.claimedSandboxName = undefined;
        this.capacityWarning = undefined;
    }

    async handleClaim() {
        this.isBusy = true;
        this.claimedSandboxName = undefined;
        this.capacityWarning = undefined;

        try {
            const result = await claimSandbox({
                templateName: this.templateName,
                purpose: this.purpose.trim(),
                description: this.description,
                force: this.force,
            });
            this.claimedSandboxName = result.sandboxName;
            this.capacityWarning = result.capacityWarning;
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Sandbox claimed',
                    message: result.sandboxName,
                    variant: 'success',
                })
            );
        } catch (error) {
            this.showError(error);
        } finally {
            this.isBusy = false;
        }
    }

    showError(error) {
        const message = error?.body?.message || error?.message || 'Unexpected error';
        this.dispatchEvent(
            new ShowToastEvent({
                title: 'Sandbox claim failed',
                message,
                variant: 'error',
            })
        );
    }
}