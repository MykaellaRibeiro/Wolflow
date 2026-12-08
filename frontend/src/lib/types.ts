export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[]

export type Database = {
  // Allows to automatically instantiate createClient with right options
  // instead of createClient<Database, { PostgrestVersion: 'XX' }>(URL, KEY)
  __InternalSupabase: {
    PostgrestVersion: "14.4"
  }
  manywolf: {
    Tables: {
      ai_flow_drafts: {
        Row: {
          ai_plan: Json | null
          created_at: string
          created_by: string | null
          error_message: string | null
          finished_at: string | null
          flow_id: string | null
          id: string
          input: Json | null
          media_id: string | null
          page_status: string | null
          source_text: string | null
          source_type: string
          status: string
          tokens_in: number | null
          tokens_out: number | null
          wa_campaign_id: string | null
          workspace_id: string
        }
        Insert: {
          ai_plan?: Json | null
          created_at?: string
          created_by?: string | null
          error_message?: string | null
          finished_at?: string | null
          flow_id?: string | null
          id?: string
          input?: Json | null
          media_id?: string | null
          page_status?: string | null
          source_text?: string | null
          source_type: string
          status?: string
          tokens_in?: number | null
          tokens_out?: number | null
          wa_campaign_id?: string | null
          workspace_id: string
        }
        Update: {
          ai_plan?: Json | null
          created_at?: string
          created_by?: string | null
          error_message?: string | null
          finished_at?: string | null
          flow_id?: string | null
          id?: string
          input?: Json | null
          media_id?: string | null
          page_status?: string | null
          source_text?: string | null
          source_type?: string
          status?: string
          tokens_in?: number | null
          tokens_out?: number | null
          wa_campaign_id?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "ai_flow_drafts_flow_id_fkey"
            columns: ["flow_id"]
            isOneToOne: false
            referencedRelation: "flows"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ai_flow_drafts_flow_id_fkey"
            columns: ["flow_id"]
            isOneToOne: false
            referencedRelation: "flows_overview"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ai_flow_drafts_wa_campaign_id_fkey"
            columns: ["wa_campaign_id"]
            isOneToOne: false
            referencedRelation: "wa_group_campaigns"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "ai_flow_drafts_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      consent_terms: {
        Row: {
          body: string
          created_at: string
          version: string
        }
        Insert: {
          body: string
          created_at?: string
          version: string
        }
        Update: {
          body?: string
          created_at?: string
          version?: string
        }
        Relationships: []
      }
      contact_channels: {
        Row: {
          channel: string
          contact_id: string
          created_at: string
          external_id: string
          id: string
          workspace_id: string
        }
        Insert: {
          channel: string
          contact_id: string
          created_at?: string
          external_id: string
          id?: string
          workspace_id: string
        }
        Update: {
          channel?: string
          contact_id?: string
          created_at?: string
          external_id?: string
          id?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "contact_channels_contact_fkey"
            columns: ["contact_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      contact_email_consents: {
        Row: {
          contact_id: string
          created_at: string
          email: string
          granted_at: string
          granted_by: string
          import_id: string
          source: string
          terms_sha256: string
          terms_version: string
          workspace_id: string
        }
        Insert: {
          contact_id: string
          created_at?: string
          email: string
          granted_at: string
          granted_by: string
          import_id: string
          source: string
          terms_sha256: string
          terms_version: string
          workspace_id: string
        }
        Update: {
          contact_id?: string
          created_at?: string
          email?: string
          granted_at?: string
          granted_by?: string
          import_id?: string
          source?: string
          terms_sha256?: string
          terms_version?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "contact_email_consents_contact_fkey"
            columns: ["contact_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "contact_email_consents_import_fkey"
            columns: ["import_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contact_imports"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "contact_email_consents_terms_version_fkey"
            columns: ["terms_version"]
            isOneToOne: false
            referencedRelation: "consent_terms"
            referencedColumns: ["version"]
          },
        ]
      }
      contact_field_values: {
        Row: {
          contact_id: string
          field_id: string
          updated_at: string
          value: Json | null
          workspace_id: string
        }
        Insert: {
          contact_id: string
          field_id: string
          updated_at?: string
          value?: Json | null
          workspace_id: string
        }
        Update: {
          contact_id?: string
          field_id?: string
          updated_at?: string
          value?: Json | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "contact_field_values_contact_fkey"
            columns: ["contact_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "contact_field_values_field_fkey"
            columns: ["field_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "custom_fields"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      contact_import_issues: {
        Row: {
          import_id: string
          line_no: number
          reason: string
          workspace_id: string
        }
        Insert: {
          import_id: string
          line_no: number
          reason: string
          workspace_id: string
        }
        Update: {
          import_id?: string
          line_no?: number
          reason?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "contact_import_issues_import_fkey"
            columns: ["import_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contact_imports"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      contact_import_purge: {
        Row: {
          created_at: string
          import_id: string
          workspace_id: string
        }
        Insert: {
          created_at?: string
          import_id: string
          workspace_id: string
        }
        Update: {
          created_at?: string
          import_id?: string
          workspace_id?: string
        }
        Relationships: []
      }
      contact_imports: {
        Row: {
          consent_source: string | null
          consented_at: string | null
          consented_by: string | null
          created_at: string
          created_by: string
          created_count: number
          encoding: string
          file_deleted_at: string | null
          file_name: string
          file_sha256: string
          file_size: number
          finished_at: string | null
          id: string
          mapping: Json
          new_tags: number
          processed_through: number
          status: string
          terms_sha256: string | null
          terms_version: string | null
          total_rows: number
          updated_count: number
          workspace_id: string
        }
        Insert: {
          consent_source?: string | null
          consented_at?: string | null
          consented_by?: string | null
          created_at?: string
          created_by: string
          created_count?: number
          encoding: string
          file_deleted_at?: string | null
          file_name: string
          file_sha256: string
          file_size: number
          finished_at?: string | null
          id?: string
          mapping: Json
          new_tags?: number
          processed_through?: number
          status?: string
          terms_sha256?: string | null
          terms_version?: string | null
          total_rows: number
          updated_count?: number
          workspace_id: string
        }
        Update: {
          consent_source?: string | null
          consented_at?: string | null
          consented_by?: string | null
          created_at?: string
          created_by?: string
          created_count?: number
          encoding?: string
          file_deleted_at?: string | null
          file_name?: string
          file_sha256?: string
          file_size?: number
          finished_at?: string | null
          id?: string
          mapping?: Json
          new_tags?: number
          processed_through?: number
          status?: string
          terms_sha256?: string | null
          terms_version?: string | null
          total_rows?: number
          updated_count?: number
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "contact_imports_terms_version_fkey"
            columns: ["terms_version"]
            isOneToOne: false
            referencedRelation: "consent_terms"
            referencedColumns: ["version"]
          },
          {
            foreignKeyName: "contact_imports_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      contact_tags: {
        Row: {
          contact_id: string
          created_at: string
          tag_id: string
          workspace_id: string
        }
        Insert: {
          contact_id: string
          created_at?: string
          tag_id: string
          workspace_id: string
        }
        Update: {
          contact_id?: string
          created_at?: string
          tag_id?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "contact_tags_contact_fkey"
            columns: ["contact_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "contact_tags_tag_fkey"
            columns: ["tag_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "tags"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      contacts: {
        Row: {
          avatar_url: string | null
          created_at: string
          email: string | null
          email_review_at: string | null
          email_review_import_id: string | null
          first_name: string | null
          id: string
          last_seen_at: string | null
          name: string | null
          phone: string | null
          profile_checked_at: string | null
          profile_retry_at: string | null
          unreachable_at: string | null
          updated_at: string
          username: string | null
          workspace_id: string
        }
        Insert: {
          avatar_url?: string | null
          created_at?: string
          email?: string | null
          email_review_at?: string | null
          email_review_import_id?: string | null
          first_name?: string | null
          id?: string
          last_seen_at?: string | null
          name?: string | null
          phone?: string | null
          profile_checked_at?: string | null
          profile_retry_at?: string | null
          unreachable_at?: string | null
          updated_at?: string
          username?: string | null
          workspace_id: string
        }
        Update: {
          avatar_url?: string | null
          created_at?: string
          email?: string | null
          email_review_at?: string | null
          email_review_import_id?: string | null
          first_name?: string | null
          id?: string
          last_seen_at?: string | null
          name?: string | null
          phone?: string | null
          profile_checked_at?: string | null
          profile_retry_at?: string | null
          unreachable_at?: string | null
          updated_at?: string
          username?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "contacts_email_review_import_id_fkey"
            columns: ["email_review_import_id"]
            isOneToOne: false
            referencedRelation: "contact_imports"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "contacts_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      conversations: {
        Row: {
          assigned_to: string | null
          automation_paused: boolean
          channel: string
          contact_id: string
          created_at: string
          id: string
          ig_account_id: string | null
          inbound_seq: number
          last_inbound_at: string | null
          last_message_at: string | null
          last_message_preview: string | null
          last_read_watermark: string | null
          lead_engaged_at: string | null
          resolved_at: string | null
          status: string
          unread_count: number
          workspace_id: string
        }
        Insert: {
          assigned_to?: string | null
          automation_paused?: boolean
          channel: string
          contact_id: string
          created_at?: string
          id?: string
          ig_account_id?: string | null
          inbound_seq?: number
          last_inbound_at?: string | null
          last_message_at?: string | null
          last_message_preview?: string | null
          last_read_watermark?: string | null
          lead_engaged_at?: string | null
          resolved_at?: string | null
          status?: string
          unread_count?: number
          workspace_id: string
        }
        Update: {
          assigned_to?: string | null
          automation_paused?: boolean
          channel?: string
          contact_id?: string
          created_at?: string
          id?: string
          ig_account_id?: string | null
          inbound_seq?: number
          last_inbound_at?: string | null
          last_message_at?: string | null
          last_message_preview?: string | null
          last_read_watermark?: string | null
          lead_engaged_at?: string | null
          resolved_at?: string | null
          status?: string
          unread_count?: number
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "conversations_contact_fkey"
            columns: ["contact_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "conversations_ig_account_fkey"
            columns: ["ig_account_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "ig_accounts"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      custom_fields: {
        Row: {
          created_at: string
          field_type: string
          id: string
          key: string
          label: string
          workspace_id: string
        }
        Insert: {
          created_at?: string
          field_type?: string
          id?: string
          key: string
          label: string
          workspace_id: string
        }
        Update: {
          created_at?: string
          field_type?: string
          id?: string
          key?: string
          label?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "custom_fields_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      email_assets: {
        Row: {
          bytes: number
          content_type: string
          created_at: string
          created_by: string
          id: string
          path: string
          sha256: string
          uploaded_at: string | null
          workspace_id: string
        }
        Insert: {
          bytes: number
          content_type: string
          created_at?: string
          created_by: string
          id?: string
          path: string
          sha256: string
          uploaded_at?: string | null
          workspace_id: string
        }
        Update: {
          bytes?: number
          content_type?: string
          created_at?: string
          created_by?: string
          id?: string
          path?: string
          sha256?: string
          uploaded_at?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_assets_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      email_campaign_batches: {
        Row: {
          attempts: number
          batch_no: number
          campaign_id: string
          claimed_at: string
          first_sent_at: string
          idempotency_key: string
          last_error_code: string | null
          next_attempt_at: string | null
          payload_sha256: string | null
          state: string
          updated_at: string
          workspace_id: string
        }
        Insert: {
          attempts?: number
          batch_no: number
          campaign_id: string
          claimed_at?: string
          first_sent_at?: string
          idempotency_key: string
          last_error_code?: string | null
          next_attempt_at?: string | null
          payload_sha256?: string | null
          state?: string
          updated_at?: string
          workspace_id: string
        }
        Update: {
          attempts?: number
          batch_no?: number
          campaign_id?: string
          claimed_at?: string
          first_sent_at?: string
          idempotency_key?: string
          last_error_code?: string | null
          next_attempt_at?: string | null
          payload_sha256?: string | null
          state?: string
          updated_at?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_campaign_batches_campaign_fkey"
            columns: ["campaign_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "email_campaigns"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      email_campaign_exclusions: {
        Row: {
          campaign_id: string
          contact_id: string
          created_at: string
          created_by: string | null
          workspace_id: string
        }
        Insert: {
          campaign_id: string
          contact_id: string
          created_at?: string
          created_by?: string | null
          workspace_id: string
        }
        Update: {
          campaign_id?: string
          contact_id?: string
          created_at?: string
          created_by?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_campaign_exclusions_campaign_fkey"
            columns: ["campaign_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "email_campaigns"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "email_campaign_exclusions_contact_fkey"
            columns: ["contact_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      email_campaign_recipients: {
        Row: {
          batch_no: number | null
          campaign_id: string
          claimed_at: string | null
          click_count: number
          clicked_at: string | null
          contact_id: string
          created_at: string
          delivered_at: string | null
          email: string
          error_code: string | null
          id: string
          open_count: number
          opened_at: string | null
          position: number | null
          resend_email_id: string | null
          send_alone: boolean
          sent_at: string | null
          status: string
          unsubscribe_token_hash: string
          unsubscribed_at: string | null
          updated_at: string
          variables: Json | null
          workspace_id: string
        }
        Insert: {
          batch_no?: number | null
          campaign_id: string
          claimed_at?: string | null
          click_count?: number
          clicked_at?: string | null
          contact_id: string
          created_at?: string
          delivered_at?: string | null
          email: string
          error_code?: string | null
          id?: string
          open_count?: number
          opened_at?: string | null
          position?: number | null
          resend_email_id?: string | null
          send_alone?: boolean
          sent_at?: string | null
          status?: string
          unsubscribe_token_hash: string
          unsubscribed_at?: string | null
          updated_at?: string
          variables?: Json | null
          workspace_id: string
        }
        Update: {
          batch_no?: number | null
          campaign_id?: string
          claimed_at?: string | null
          click_count?: number
          clicked_at?: string | null
          contact_id?: string
          created_at?: string
          delivered_at?: string | null
          email?: string
          error_code?: string | null
          id?: string
          open_count?: number
          opened_at?: string | null
          position?: number | null
          resend_email_id?: string | null
          send_alone?: boolean
          sent_at?: string | null
          status?: string
          unsubscribe_token_hash?: string
          unsubscribed_at?: string | null
          updated_at?: string
          variables?: Json | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_campaign_recipients_campaign_fkey"
            columns: ["campaign_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "email_campaigns"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "email_campaign_recipients_contact_fkey"
            columns: ["contact_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      email_campaign_snapshots: {
        Row: {
          campaign_id: string
          company_address: string
          created_at: string
          email_domain_id: string | null
          footer_reason: string | null
          from_local: string
          from_name: string
          html: string
          preheader: string | null
          reply_to: string | null
          subject: string
          template_id: string
          text: string
          utm: Json | null
          variables: string[]
          workspace_id: string
          workspace_name: string | null
        }
        Insert: {
          campaign_id: string
          company_address: string
          created_at?: string
          email_domain_id?: string | null
          footer_reason?: string | null
          from_local: string
          from_name: string
          html: string
          preheader?: string | null
          reply_to?: string | null
          subject: string
          template_id: string
          text: string
          utm?: Json | null
          variables: string[]
          workspace_id: string
          workspace_name?: string | null
        }
        Update: {
          campaign_id?: string
          company_address?: string
          created_at?: string
          email_domain_id?: string | null
          footer_reason?: string | null
          from_local?: string
          from_name?: string
          html?: string
          preheader?: string | null
          reply_to?: string | null
          subject?: string
          template_id?: string
          text?: string
          utm?: Json | null
          variables?: string[]
          workspace_id?: string
          workspace_name?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "email_campaign_snapshots_campaign_fkey"
            columns: ["campaign_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "email_campaigns"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "email_campaign_snapshots_email_domain_id_fkey"
            columns: ["email_domain_id"]
            isOneToOne: false
            referencedRelation: "email_domains"
            referencedColumns: ["id"]
          },
        ]
      }
      email_campaigns: {
        Row: {
          created_at: string
          created_by: string | null
          deleted_at: string | null
          failed_count: number
          failed_reason: string | null
          finished_at: string | null
          from_local: string
          id: string
          name: string
          pause_reason: string | null
          paused_at: string | null
          preheader: string | null
          recipients_total: number
          reply_to: string | null
          revision: number
          scheduled_at: string | null
          sent_count: number
          skipped_count: number
          started_at: string | null
          status: string
          subject: string | null
          tag_any: string[]
          tag_none: string[]
          template_id: string | null
          unknown_count: number
          updated_at: string
          updated_by: string | null
          utm: Json | null
          workspace_id: string
        }
        Insert: {
          created_at?: string
          created_by?: string | null
          deleted_at?: string | null
          failed_count?: number
          failed_reason?: string | null
          finished_at?: string | null
          from_local?: string
          id?: string
          name: string
          pause_reason?: string | null
          paused_at?: string | null
          preheader?: string | null
          recipients_total?: number
          reply_to?: string | null
          revision?: number
          scheduled_at?: string | null
          sent_count?: number
          skipped_count?: number
          started_at?: string | null
          status?: string
          subject?: string | null
          tag_any?: string[]
          tag_none?: string[]
          template_id?: string | null
          unknown_count?: number
          updated_at?: string
          updated_by?: string | null
          utm?: Json | null
          workspace_id: string
        }
        Update: {
          created_at?: string
          created_by?: string | null
          deleted_at?: string | null
          failed_count?: number
          failed_reason?: string | null
          finished_at?: string | null
          from_local?: string
          id?: string
          name?: string
          pause_reason?: string | null
          paused_at?: string | null
          preheader?: string | null
          recipients_total?: number
          reply_to?: string | null
          revision?: number
          scheduled_at?: string | null
          sent_count?: number
          skipped_count?: number
          started_at?: string | null
          status?: string
          subject?: string | null
          tag_any?: string[]
          tag_none?: string[]
          template_id?: string | null
          unknown_count?: number
          updated_at?: string
          updated_by?: string | null
          utm?: Json | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_campaigns_template_fkey"
            columns: ["template_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "email_templates"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "email_campaigns_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      email_domain_root_grants: {
        Row: {
          created_at: string
          root: string
          workspace_id: string
        }
        Insert: {
          created_at?: string
          root: string
          workspace_id: string
        }
        Update: {
          created_at?: string
          root?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_domain_root_grants_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      email_domains: {
        Row: {
          applied_seq: number | null
          check_seq: number
          check_until: string | null
          click_tracking: boolean | null
          created_at: string
          created_by: string | null
          dmarc_checked_at: string | null
          dmarc_status: string | null
          id: string
          last_checked_at: string | null
          last_error: string | null
          name: string
          open_tracking: boolean | null
          provider_call_at: string | null
          records: Json
          region: string
          removal_partial_at: string | null
          removal_token: string | null
          removing_at: string | null
          removing_from: string | null
          resend_domain_id: string | null
          status: string
          tracking_subdomain: string | null
          updated_at: string
          verified_at: string | null
          verify_requested_at: string | null
          workspace_id: string
        }
        Insert: {
          applied_seq?: number | null
          check_seq?: number
          check_until?: string | null
          click_tracking?: boolean | null
          created_at?: string
          created_by?: string | null
          dmarc_checked_at?: string | null
          dmarc_status?: string | null
          id?: string
          last_checked_at?: string | null
          last_error?: string | null
          name: string
          open_tracking?: boolean | null
          provider_call_at?: string | null
          records?: Json
          region?: string
          removal_partial_at?: string | null
          removal_token?: string | null
          removing_at?: string | null
          removing_from?: string | null
          resend_domain_id?: string | null
          status?: string
          tracking_subdomain?: string | null
          updated_at?: string
          verified_at?: string | null
          verify_requested_at?: string | null
          workspace_id: string
        }
        Update: {
          applied_seq?: number | null
          check_seq?: number
          check_until?: string | null
          click_tracking?: boolean | null
          created_at?: string
          created_by?: string | null
          dmarc_checked_at?: string | null
          dmarc_status?: string | null
          id?: string
          last_checked_at?: string | null
          last_error?: string | null
          name?: string
          open_tracking?: boolean | null
          provider_call_at?: string | null
          records?: Json
          region?: string
          removal_partial_at?: string | null
          removal_token?: string | null
          removing_at?: string | null
          removing_from?: string | null
          resend_domain_id?: string | null
          status?: string
          tracking_subdomain?: string | null
          updated_at?: string
          verified_at?: string | null
          verify_requested_at?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_domains_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: true
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      email_events: {
        Row: {
          bounce_type: string | null
          campaign_id: string
          created_at: string
          id: number
          link_url: string | null
          occurred_at: string
          recipient_id: string
          svix_id: string
          type: string
          workspace_id: string
        }
        Insert: {
          bounce_type?: string | null
          campaign_id: string
          created_at?: string
          id?: number
          link_url?: string | null
          occurred_at: string
          recipient_id: string
          svix_id: string
          type: string
          workspace_id: string
        }
        Update: {
          bounce_type?: string | null
          campaign_id?: string
          created_at?: string
          id?: number
          link_url?: string | null
          occurred_at?: string
          recipient_id?: string
          svix_id?: string
          type?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_events_recipient_id_fkey"
            columns: ["recipient_id"]
            isOneToOne: false
            referencedRelation: "email_campaign_recipients"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "email_events_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      email_events_pending: {
        Row: {
          bounce_type: string | null
          link_url: string | null
          occurred_at: string
          received_at: string
          resend_email_id: string
          svix_id: string
          type: string
        }
        Insert: {
          bounce_type?: string | null
          link_url?: string | null
          occurred_at: string
          received_at?: string
          resend_email_id: string
          svix_id: string
          type: string
        }
        Update: {
          bounce_type?: string | null
          link_url?: string | null
          occurred_at?: string
          received_at?: string
          resend_email_id?: string
          svix_id?: string
          type?: string
        }
        Relationships: []
      }
      email_send_gate: {
        Row: {
          id: boolean
          mode: string
          updated_at: string
        }
        Insert: {
          id?: boolean
          mode?: string
          updated_at?: string
        }
        Update: {
          id?: boolean
          mode?: string
          updated_at?: string
        }
        Relationships: []
      }
      email_send_quota: {
        Row: {
          cap_day: string
          daily_cap: number
          updated_at: string
          workspace_id: string
        }
        Insert: {
          cap_day: string
          daily_cap?: number
          updated_at?: string
          workspace_id: string
        }
        Update: {
          cap_day?: string
          daily_cap?: number
          updated_at?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_send_quota_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: true
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      email_send_releases: {
        Row: {
          initial_cap: number
          note: string | null
          released_at: string
          released_by: string | null
          reputation_paused_at: string | null
          reputation_reason: string | null
          revoked_at: string | null
          revoked_by: string | null
          updated_at: string
          workspace_id: string
        }
        Insert: {
          initial_cap?: number
          note?: string | null
          released_at?: string
          released_by?: string | null
          reputation_paused_at?: string | null
          reputation_reason?: string | null
          revoked_at?: string | null
          revoked_by?: string | null
          updated_at?: string
          workspace_id: string
        }
        Update: {
          initial_cap?: number
          note?: string | null
          released_at?: string
          released_by?: string | null
          reputation_paused_at?: string | null
          reputation_reason?: string | null
          revoked_at?: string | null
          revoked_by?: string | null
          updated_at?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_send_releases_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: true
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      email_sender_lease: {
        Row: {
          id: boolean
          lease_until: string | null
          owner: string | null
        }
        Insert: {
          id?: boolean
          lease_until?: string | null
          owner?: string | null
        }
        Update: {
          id?: boolean
          lease_until?: string | null
          owner?: string | null
        }
        Relationships: []
      }
      email_sender_settings: {
        Row: {
          company_address: string
          footer_reason: string | null
          from_name: string
          updated_at: string
          updated_by: string | null
          workspace_id: string
        }
        Insert: {
          company_address: string
          footer_reason?: string | null
          from_name: string
          updated_at?: string
          updated_by?: string | null
          workspace_id: string
        }
        Update: {
          company_address?: string
          footer_reason?: string | null
          from_name?: string
          updated_at?: string
          updated_by?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_sender_settings_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: true
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      email_suppressions: {
        Row: {
          created_at: string
          email: string
          reason: string
          workspace_id: string
        }
        Insert: {
          created_at?: string
          email: string
          reason: string
          workspace_id: string
        }
        Update: {
          created_at?: string
          email?: string
          reason?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_suppressions_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      email_template_imports: {
        Row: {
          created_at: string
          created_by: string | null
          error_message: string | null
          fallback_layers: Json
          figma_url: string
          file_key: string
          finished_at: string | null
          id: string
          node_id: string
          status: string
          template_id: string | null
          workspace_id: string
        }
        Insert: {
          created_at?: string
          created_by?: string | null
          error_message?: string | null
          fallback_layers?: Json
          figma_url: string
          file_key: string
          finished_at?: string | null
          id?: string
          node_id: string
          status?: string
          template_id?: string | null
          workspace_id: string
        }
        Update: {
          created_at?: string
          created_by?: string | null
          error_message?: string | null
          fallback_layers?: Json
          figma_url?: string
          file_key?: string
          finished_at?: string | null
          id?: string
          node_id?: string
          status?: string
          template_id?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_template_imports_template_fkey"
            columns: ["template_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "email_templates"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "email_template_imports_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      email_templates: {
        Row: {
          created_at: string
          created_by: string
          deleted_at: string | null
          html: string
          id: string
          kind: string
          name: string
          revision: number
          source: string
          text: string
          updated_at: string
          updated_by: string
          variables: string[]
          workspace_id: string
        }
        Insert: {
          created_at?: string
          created_by: string
          deleted_at?: string | null
          html: string
          id?: string
          kind: string
          name: string
          revision?: number
          source: string
          text: string
          updated_at?: string
          updated_by: string
          variables?: string[]
          workspace_id: string
        }
        Update: {
          created_at?: string
          created_by?: string
          deleted_at?: string | null
          html?: string
          id?: string
          kind?: string
          name?: string
          revision?: number
          source?: string
          text?: string
          updated_at?: string
          updated_by?: string
          variables?: string[]
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_templates_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      email_test_sends: {
        Row: {
          campaign_id: string | null
          created_at: string
          error_code: string | null
          finished_at: string | null
          id: string
          member_ids: string[]
          recipients: number
          requested_by: string | null
          state: string
          template_id: string | null
          workspace_id: string
        }
        Insert: {
          campaign_id?: string | null
          created_at?: string
          error_code?: string | null
          finished_at?: string | null
          id?: string
          member_ids: string[]
          recipients: number
          requested_by?: string | null
          state?: string
          template_id?: string | null
          workspace_id: string
        }
        Update: {
          campaign_id?: string | null
          created_at?: string
          error_code?: string | null
          finished_at?: string | null
          id?: string
          member_ids?: string[]
          recipients?: number
          requested_by?: string | null
          state?: string
          template_id?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "email_test_sends_campaign_fkey"
            columns: ["campaign_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "email_campaigns"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "email_test_sends_template_fkey"
            columns: ["template_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "email_templates"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "email_test_sends_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      flow_assets: {
        Row: {
          created_at: string
          created_by: string
          id: string
          kind: string
          mime: string
          original_name: string
          path: string
          sha256: string
          size_bytes: number
          uploaded_at: string | null
          workspace_id: string
        }
        Insert: {
          created_at?: string
          created_by: string
          id: string
          kind: string
          mime: string
          original_name: string
          path: string
          sha256: string
          size_bytes: number
          uploaded_at?: string | null
          workspace_id: string
        }
        Update: {
          created_at?: string
          created_by?: string
          id?: string
          kind?: string
          mime?: string
          original_name?: string
          path?: string
          sha256?: string
          size_bytes?: number
          uploaded_at?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "flow_assets_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      flow_run_steps: {
        Row: {
          created_at: string
          error_message: string | null
          id: number
          node_id: string
          run_id: string
          status: string
          workspace_id: string
        }
        Insert: {
          created_at?: string
          error_message?: string | null
          id?: number
          node_id: string
          run_id: string
          status: string
          workspace_id: string
        }
        Update: {
          created_at?: string
          error_message?: string | null
          id?: number
          node_id?: string
          run_id?: string
          status?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "flow_run_steps_run_fkey"
            columns: ["run_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "flow_runs"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      flow_runs: {
        Row: {
          contact_id: string
          created_at: string
          current_node_id: string | null
          finished_at: string | null
          flow_version_id: string
          id: string
          interrupted_by_run_id: string | null
          last_error: string | null
          next_run_at: string | null
          owner_claim_token: string | null
          owner_job_id: number | null
          private_reply_sent_at: string | null
          source_ref: string
          status: string
          trigger_id: string
          updated_at: string
          waiting_until: string | null
          workspace_id: string
        }
        Insert: {
          contact_id: string
          created_at?: string
          current_node_id?: string | null
          finished_at?: string | null
          flow_version_id: string
          id?: string
          interrupted_by_run_id?: string | null
          last_error?: string | null
          next_run_at?: string | null
          owner_claim_token?: string | null
          owner_job_id?: number | null
          private_reply_sent_at?: string | null
          source_ref: string
          status?: string
          trigger_id: string
          updated_at?: string
          waiting_until?: string | null
          workspace_id: string
        }
        Update: {
          contact_id?: string
          created_at?: string
          current_node_id?: string | null
          finished_at?: string | null
          flow_version_id?: string
          id?: string
          interrupted_by_run_id?: string | null
          last_error?: string | null
          next_run_at?: string | null
          owner_claim_token?: string | null
          owner_job_id?: number | null
          private_reply_sent_at?: string | null
          source_ref?: string
          status?: string
          trigger_id?: string
          updated_at?: string
          waiting_until?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "flow_runs_contact_fkey"
            columns: ["contact_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "flow_runs_interrupted_by_fkey"
            columns: ["interrupted_by_run_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "flow_runs"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "flow_runs_trigger_fkey"
            columns: ["trigger_id", "flow_version_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "flow_triggers"
            referencedColumns: ["id", "flow_version_id", "workspace_id"]
          },
          {
            foreignKeyName: "flow_runs_version_fkey"
            columns: ["flow_version_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "flow_versions"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      flow_triggers: {
        Row: {
          active: boolean
          armed_at: string | null
          armed_from: string | null
          bound_media_id: string | null
          created_at: string
          flow_id: string
          flow_version_id: string
          id: string
          ig_account_id: string
          keywords: string[]
          kind: string
          match_mode: string
          media_id: string | null
          post_mode: string
          workspace_id: string
        }
        Insert: {
          active?: boolean
          armed_at?: string | null
          armed_from?: string | null
          bound_media_id?: string | null
          created_at?: string
          flow_id: string
          flow_version_id: string
          id?: string
          ig_account_id: string
          keywords?: string[]
          kind: string
          match_mode?: string
          media_id?: string | null
          post_mode?: string
          workspace_id: string
        }
        Update: {
          active?: boolean
          armed_at?: string | null
          armed_from?: string | null
          bound_media_id?: string | null
          created_at?: string
          flow_id?: string
          flow_version_id?: string
          id?: string
          ig_account_id?: string
          keywords?: string[]
          kind?: string
          match_mode?: string
          media_id?: string | null
          post_mode?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "flow_triggers_account_fkey"
            columns: ["ig_account_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "ig_accounts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "flow_triggers_flow_fkey"
            columns: ["flow_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "flows"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "flow_triggers_flow_fkey"
            columns: ["flow_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "flows_overview"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "flow_triggers_version_fkey"
            columns: ["flow_version_id", "flow_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "flow_versions"
            referencedColumns: ["id", "flow_id", "workspace_id"]
          },
        ]
      }
      flow_versions: {
        Row: {
          flow_id: string
          graph: Json
          id: string
          published_at: string
          published_by: string | null
          version: number
          workspace_id: string
        }
        Insert: {
          flow_id: string
          graph: Json
          id?: string
          published_at?: string
          published_by?: string | null
          version: number
          workspace_id: string
        }
        Update: {
          flow_id?: string
          graph?: Json
          id?: string
          published_at?: string
          published_by?: string | null
          version?: number
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "flow_versions_flow_fkey"
            columns: ["flow_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "flows"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "flow_versions_flow_fkey"
            columns: ["flow_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "flows_overview"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      flows: {
        Row: {
          active_version_id: string | null
          archived_at: string | null
          created_at: string
          created_by: string | null
          deleted_at: string | null
          draft_graph: Json
          draft_revision: number
          id: string
          name: string
          status: string
          updated_at: string
          workspace_id: string
        }
        Insert: {
          active_version_id?: string | null
          archived_at?: string | null
          created_at?: string
          created_by?: string | null
          deleted_at?: string | null
          draft_graph?: Json
          draft_revision?: number
          id?: string
          name: string
          status?: string
          updated_at?: string
          workspace_id: string
        }
        Update: {
          active_version_id?: string | null
          archived_at?: string | null
          created_at?: string
          created_by?: string | null
          deleted_at?: string | null
          draft_graph?: Json
          draft_revision?: number
          id?: string
          name?: string
          status?: string
          updated_at?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "flows_active_version_fkey"
            columns: ["active_version_id", "id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "flow_versions"
            referencedColumns: ["id", "flow_id", "workspace_id"]
          },
          {
            foreignKeyName: "flows_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      ig_accounts: {
        Row: {
          account_type: string | null
          connected_at: string
          disconnected_at: string | null
          id: string
          ig_user_id: string
          meta_unsubscribe_at: string | null
          meta_unsubscribe_result: string | null
          name: string | null
          profile_attempt_at: string | null
          profile_picture_url: string | null
          profile_synced_at: string | null
          sends_paused_until: string | null
          status: string
          token_expires_at: string | null
          token_issued_at: string | null
          token_refresh_failures: number
          updated_at: string
          username: string | null
          vault_secret_id: string | null
          webhook_subscribed: boolean
          workspace_id: string
        }
        Insert: {
          account_type?: string | null
          connected_at?: string
          disconnected_at?: string | null
          id?: string
          ig_user_id: string
          meta_unsubscribe_at?: string | null
          meta_unsubscribe_result?: string | null
          name?: string | null
          profile_attempt_at?: string | null
          profile_picture_url?: string | null
          profile_synced_at?: string | null
          sends_paused_until?: string | null
          status?: string
          token_expires_at?: string | null
          token_issued_at?: string | null
          token_refresh_failures?: number
          updated_at?: string
          username?: string | null
          vault_secret_id?: string | null
          webhook_subscribed?: boolean
          workspace_id: string
        }
        Update: {
          account_type?: string | null
          connected_at?: string
          disconnected_at?: string | null
          id?: string
          ig_user_id?: string
          meta_unsubscribe_at?: string | null
          meta_unsubscribe_result?: string | null
          name?: string | null
          profile_attempt_at?: string | null
          profile_picture_url?: string | null
          profile_synced_at?: string | null
          sends_paused_until?: string | null
          status?: string
          token_expires_at?: string | null
          token_issued_at?: string | null
          token_refresh_failures?: number
          updated_at?: string
          username?: string | null
          vault_secret_id?: string | null
          webhook_subscribed?: boolean
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "ig_accounts_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      ig_comments: {
        Row: {
          ad_id: string | null
          ad_title: string | null
          comment_id: string
          commented_at: string | null
          contact_id: string | null
          created_at: string
          id: string
          ig_account_id: string
          media_id: string | null
          parent_comment_id: string | null
          private_reply_sent_at: string | null
          text: string | null
          workspace_id: string
        }
        Insert: {
          ad_id?: string | null
          ad_title?: string | null
          comment_id: string
          commented_at?: string | null
          contact_id?: string | null
          created_at?: string
          id?: string
          ig_account_id: string
          media_id?: string | null
          parent_comment_id?: string | null
          private_reply_sent_at?: string | null
          text?: string | null
          workspace_id: string
        }
        Update: {
          ad_id?: string | null
          ad_title?: string | null
          comment_id?: string
          commented_at?: string | null
          contact_id?: string | null
          created_at?: string
          id?: string
          ig_account_id?: string
          media_id?: string | null
          parent_comment_id?: string | null
          private_reply_sent_at?: string | null
          text?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "ig_comments_account_fkey"
            columns: ["ig_account_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "ig_accounts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "ig_comments_contact_fkey"
            columns: ["contact_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      ig_media: {
        Row: {
          caption: string | null
          id: string
          ig_account_id: string
          media_id: string
          media_type: string | null
          media_url: string | null
          permalink: string | null
          posted_at: string | null
          synced_at: string
          thumbnail_url: string | null
          workspace_id: string
        }
        Insert: {
          caption?: string | null
          id?: string
          ig_account_id: string
          media_id: string
          media_type?: string | null
          media_url?: string | null
          permalink?: string | null
          posted_at?: string | null
          synced_at?: string
          thumbnail_url?: string | null
          workspace_id: string
        }
        Update: {
          caption?: string | null
          id?: string
          ig_account_id?: string
          media_id?: string
          media_type?: string | null
          media_url?: string | null
          permalink?: string | null
          posted_at?: string | null
          synced_at?: string
          thumbnail_url?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "ig_media_account_fkey"
            columns: ["ig_account_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "ig_accounts"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      ig_rate_counters: {
        Row: {
          count: number
          ig_account_id: string
          window_start: string
        }
        Insert: {
          count?: number
          ig_account_id: string
          window_start: string
        }
        Update: {
          count?: number
          ig_account_id?: string
          window_start?: string
        }
        Relationships: [
          {
            foreignKeyName: "ig_rate_counters_ig_account_id_fkey"
            columns: ["ig_account_id"]
            isOneToOne: false
            referencedRelation: "ig_accounts"
            referencedColumns: ["id"]
          },
        ]
      }
      jobs: {
        Row: {
          attempts: number
          claim_token: string | null
          created_at: string
          dedupe_key: string | null
          id: number
          kind: string
          last_error: string | null
          locked_at: string | null
          max_attempts: number
          next_run_at: string
          payload: Json
          status: string
          updated_at: string
          workspace_id: string | null
        }
        Insert: {
          attempts?: number
          claim_token?: string | null
          created_at?: string
          dedupe_key?: string | null
          id?: number
          kind: string
          last_error?: string | null
          locked_at?: string | null
          max_attempts?: number
          next_run_at?: string
          payload?: Json
          status?: string
          updated_at?: string
          workspace_id?: string | null
        }
        Update: {
          attempts?: number
          claim_token?: string | null
          created_at?: string
          dedupe_key?: string | null
          id?: number
          kind?: string
          last_error?: string | null
          locked_at?: string | null
          max_attempts?: number
          next_run_at?: string
          payload?: Json
          status?: string
          updated_at?: string
          workspace_id?: string | null
        }
        Relationships: [
          {
            foreignKeyName: "jobs_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      memberships: {
        Row: {
          created_at: string
          role: string
          source: string
          user_id: string
          workspace_id: string
        }
        Insert: {
          created_at?: string
          role: string
          source?: string
          user_id: string
          workspace_id: string
        }
        Update: {
          created_at?: string
          role?: string
          source?: string
          user_id?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "memberships_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      messages: {
        Row: {
          attachments: Json
          body: string | null
          broadcast_id: string | null
          client_message_id: string | null
          conversation_id: string
          created_at: string
          direction: string
          error_code: string | null
          error_message: string | null
          id: string
          media_type: Database["manywolf"]["Enums"]["media_type"] | null
          node_id: string | null
          provider: string | null
          provider_message_id: string | null
          raw_payload: Json | null
          run_id: string | null
          sending_at: string | null
          sent_at: string | null
          sent_by: string | null
          status: string
          workspace_id: string
        }
        Insert: {
          attachments?: Json
          body?: string | null
          broadcast_id?: string | null
          client_message_id?: string | null
          conversation_id: string
          created_at?: string
          direction: string
          error_code?: string | null
          error_message?: string | null
          id?: string
          media_type?: Database["manywolf"]["Enums"]["media_type"] | null
          node_id?: string | null
          provider?: string | null
          provider_message_id?: string | null
          raw_payload?: Json | null
          run_id?: string | null
          sending_at?: string | null
          sent_at?: string | null
          sent_by?: string | null
          status: string
          workspace_id: string
        }
        Update: {
          attachments?: Json
          body?: string | null
          broadcast_id?: string | null
          client_message_id?: string | null
          conversation_id?: string
          created_at?: string
          direction?: string
          error_code?: string | null
          error_message?: string | null
          id?: string
          media_type?: Database["manywolf"]["Enums"]["media_type"] | null
          node_id?: string | null
          provider?: string | null
          provider_message_id?: string | null
          raw_payload?: Json | null
          run_id?: string | null
          sending_at?: string | null
          sent_at?: string | null
          sent_by?: string | null
          status?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "messages_conversation_fkey"
            columns: ["conversation_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "conversations"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "messages_run_fkey"
            columns: ["run_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "flow_runs"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      meta_capi_sends: {
        Row: {
          attempts: number
          created_at: string
          event_id: string
          fbtrace_id: string | null
          id: string
          last_error_code: string | null
          sale_id: string
          sent_at: string | null
          skip_reason: string | null
          status: string
          updated_at: string
          workspace_id: string
        }
        Insert: {
          attempts?: number
          created_at?: string
          event_id: string
          fbtrace_id?: string | null
          id?: string
          last_error_code?: string | null
          sale_id: string
          sent_at?: string | null
          skip_reason?: string | null
          status: string
          updated_at?: string
          workspace_id: string
        }
        Update: {
          attempts?: number
          created_at?: string
          event_id?: string
          fbtrace_id?: string | null
          id?: string
          last_error_code?: string | null
          sale_id?: string
          sent_at?: string | null
          skip_reason?: string | null
          status?: string
          updated_at?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "meta_capi_sends_sale_id_fkey"
            columns: ["sale_id"]
            isOneToOne: true
            referencedRelation: "sales"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "meta_capi_sends_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      meta_capi_settings: {
        Row: {
          created_at: string
          enabled: boolean
          last_error_at: string | null
          last_error_code: string | null
          last_ok_at: string | null
          legal_ack_at: string | null
          legal_ack_by: string | null
          pixel_id: string
          status: string
          test_event_code: string | null
          token_vault_id: string | null
          updated_at: string
          updated_by: string | null
          workspace_id: string
        }
        Insert: {
          created_at?: string
          enabled?: boolean
          last_error_at?: string | null
          last_error_code?: string | null
          last_ok_at?: string | null
          legal_ack_at?: string | null
          legal_ack_by?: string | null
          pixel_id: string
          status?: string
          test_event_code?: string | null
          token_vault_id?: string | null
          updated_at?: string
          updated_by?: string | null
          workspace_id: string
        }
        Update: {
          created_at?: string
          enabled?: boolean
          last_error_at?: string | null
          last_error_code?: string | null
          last_ok_at?: string | null
          legal_ack_at?: string | null
          legal_ack_by?: string | null
          pixel_id?: string
          status?: string
          test_event_code?: string | null
          token_vault_id?: string | null
          updated_at?: string
          updated_by?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "meta_capi_settings_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: true
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      notifications: {
        Row: {
          body: string
          created_at: string
          id: string
          kind: string
          read_at: string | null
          user_id: string | null
          workspace_id: string
        }
        Insert: {
          body: string
          created_at?: string
          id?: string
          kind: string
          read_at?: string | null
          user_id?: string | null
          workspace_id: string
        }
        Update: {
          body?: string
          created_at?: string
          id?: string
          kind?: string
          read_at?: string | null
          user_id?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "notifications_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      pending_message_states: {
        Row: {
          created_at: string
          provider: string
          provider_message_id: string
          state: string
          workspace_id: string
        }
        Insert: {
          created_at?: string
          provider: string
          provider_message_id: string
          state: string
          workspace_id: string
        }
        Update: {
          created_at?: string
          provider?: string
          provider_message_id?: string
          state?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "pending_message_states_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      public_link_hits: {
        Row: {
          bucket: string
          ip_hash: string
          link_key: string
        }
        Insert: {
          bucket: string
          ip_hash: string
          link_key: string
        }
        Update: {
          bucket?: string
          ip_hash?: string
          link_key?: string
        }
        Relationships: []
      }
      public_link_misses: {
        Row: {
          at: string
          id: number
          ip_hash: string
        }
        Insert: {
          at?: string
          id?: never
          ip_hash: string
        }
        Update: {
          at?: string
          id?: never
          ip_hash?: string
        }
        Relationships: []
      }
      public_links: {
        Row: {
          broadcast_id: string | null
          created_at: string
          id: string
          is_current: boolean
          kind: string
          link_code: string | null
          name: string
          position: number | null
          results_link_id: string | null
          rotation_id: string | null
          workspace_id: string
        }
        Insert: {
          broadcast_id?: string | null
          created_at?: string
          id?: string
          is_current?: boolean
          kind: string
          link_code?: string | null
          name: string
          position?: number | null
          results_link_id?: string | null
          rotation_id?: string | null
          workspace_id: string
        }
        Update: {
          broadcast_id?: string | null
          created_at?: string
          id?: string
          is_current?: boolean
          kind?: string
          link_code?: string | null
          name?: string
          position?: number | null
          results_link_id?: string | null
          rotation_id?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "public_links_broadcast_id_fkey"
            columns: ["broadcast_id"]
            isOneToOne: false
            referencedRelation: "wa_group_broadcasts"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "public_links_link_code_fkey"
            columns: ["link_code"]
            isOneToOne: false
            referencedRelation: "wa_tracked_links"
            referencedColumns: ["code"]
          },
          {
            foreignKeyName: "public_links_results_link_id_fkey"
            columns: ["results_link_id"]
            isOneToOne: false
            referencedRelation: "wa_results_links"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "public_links_rotation_id_fkey"
            columns: ["rotation_id"]
            isOneToOne: false
            referencedRelation: "wa_rotations"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "public_links_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      public_name_changes: {
        Row: {
          created_at: string
          id: number
          target: string
          workspace_id: string
        }
        Insert: {
          created_at?: string
          id?: never
          target: string
          workspace_id: string
        }
        Update: {
          created_at?: string
          id?: never
          target?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "public_name_changes_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      public_replies: {
        Row: {
          body: string
          comment_id: string
          created_at: string
          error_code: string | null
          error_message: string | null
          id: string
          node_id: string
          provider_reply_id: string | null
          run_id: string
          sent_at: string | null
          status: string
          workspace_id: string
        }
        Insert: {
          body: string
          comment_id: string
          created_at?: string
          error_code?: string | null
          error_message?: string | null
          id?: string
          node_id: string
          provider_reply_id?: string | null
          run_id: string
          sent_at?: string | null
          status?: string
          workspace_id: string
        }
        Update: {
          body?: string
          comment_id?: string
          created_at?: string
          error_code?: string | null
          error_message?: string | null
          id?: string
          node_id?: string
          provider_reply_id?: string | null
          run_id?: string
          sent_at?: string | null
          status?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "public_replies_run_fkey"
            columns: ["run_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "flow_runs"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      sales: {
        Row: {
          amount_minor: number
          attributed_id: string | null
          attributed_kind: string | null
          attribution: string
          canceled_at: string | null
          contact_id: string | null
          created_at: string
          currency: string
          email: string | null
          id: string
          match_by: string
          occurred_at: string
          order_id: string
          paid_at: string | null
          phone: string | null
          pii_cleared_at: string | null
          refunded_at: string | null
          source_id: string
          status: string
          tracking: Json | null
          updated_at: string
          utm: Json | null
          workspace_id: string
        }
        Insert: {
          amount_minor: number
          attributed_id?: string | null
          attributed_kind?: string | null
          attribution?: string
          canceled_at?: string | null
          contact_id?: string | null
          created_at?: string
          currency: string
          email?: string | null
          id?: string
          match_by: string
          occurred_at: string
          order_id: string
          paid_at?: string | null
          phone?: string | null
          pii_cleared_at?: string | null
          refunded_at?: string | null
          source_id: string
          status: string
          tracking?: Json | null
          updated_at?: string
          utm?: Json | null
          workspace_id: string
        }
        Update: {
          amount_minor?: number
          attributed_id?: string | null
          attributed_kind?: string | null
          attribution?: string
          canceled_at?: string | null
          contact_id?: string | null
          created_at?: string
          currency?: string
          email?: string | null
          id?: string
          match_by?: string
          occurred_at?: string
          order_id?: string
          paid_at?: string | null
          phone?: string | null
          pii_cleared_at?: string | null
          refunded_at?: string | null
          source_id?: string
          status?: string
          tracking?: Json | null
          updated_at?: string
          utm?: Json | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "sales_contact_fkey"
            columns: ["contact_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "sales_source_fkey"
            columns: ["source_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "sales_sources"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "sales_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      sales_sources: {
        Row: {
          created_at: string
          created_by: string | null
          disabled_at: string | null
          enabled: boolean
          id: string
          last_event_at: string | null
          name: string
          provider: string
          secret_vault_id: string | null
          updated_at: string
          workspace_id: string
        }
        Insert: {
          created_at?: string
          created_by?: string | null
          disabled_at?: string | null
          enabled?: boolean
          id?: string
          last_event_at?: string | null
          name: string
          provider?: string
          secret_vault_id?: string | null
          updated_at?: string
          workspace_id: string
        }
        Update: {
          created_at?: string
          created_by?: string | null
          disabled_at?: string | null
          enabled?: boolean
          id?: string
          last_event_at?: string | null
          name?: string
          provider?: string
          secret_vault_id?: string | null
          updated_at?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "sales_sources_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      tags: {
        Row: {
          created_at: string
          id: string
          name: string
          workspace_id: string
        }
        Insert: {
          created_at?: string
          id?: string
          name: string
          workspace_id: string
        }
        Update: {
          created_at?: string
          id?: string
          name?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "tags_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      wa_accounts: {
        Row: {
          connected_at: string | null
          created_at: string
          disconnect_requested_at: string | null
          evolution_deleted_at: string | null
          evolution_instance: string | null
          group_send_count: number
          group_send_day: string | null
          group_send_next_at: string | null
          id: string
          phone: string | null
          private_send_risk_accepted_at: string | null
          private_send_risk_accepted_by: string | null
          private_send_risk_accepted_email: string | null
          private_send_risk_terms_version: string | null
          profile_name: string | null
          provider: string
          removed_at: string | null
          status: string
          status_event_at: string
          status_reason: string | null
          sync_released_at: string | null
          sync_released_by: string | null
          sync_released_phone: string | null
          updated_at: string
          workspace_id: string
        }
        Insert: {
          connected_at?: string | null
          created_at?: string
          disconnect_requested_at?: string | null
          evolution_deleted_at?: string | null
          evolution_instance?: string | null
          group_send_count?: number
          group_send_day?: string | null
          group_send_next_at?: string | null
          id?: string
          phone?: string | null
          private_send_risk_accepted_at?: string | null
          private_send_risk_accepted_by?: string | null
          private_send_risk_accepted_email?: string | null
          private_send_risk_terms_version?: string | null
          profile_name?: string | null
          provider: string
          removed_at?: string | null
          status?: string
          status_event_at?: string
          status_reason?: string | null
          sync_released_at?: string | null
          sync_released_by?: string | null
          sync_released_phone?: string | null
          updated_at?: string
          workspace_id: string
        }
        Update: {
          connected_at?: string | null
          created_at?: string
          disconnect_requested_at?: string | null
          evolution_deleted_at?: string | null
          evolution_instance?: string | null
          group_send_count?: number
          group_send_day?: string | null
          group_send_next_at?: string | null
          id?: string
          phone?: string | null
          private_send_risk_accepted_at?: string | null
          private_send_risk_accepted_by?: string | null
          private_send_risk_accepted_email?: string | null
          private_send_risk_terms_version?: string | null
          profile_name?: string | null
          provider?: string
          removed_at?: string | null
          status?: string
          status_event_at?: string
          status_reason?: string | null
          sync_released_at?: string | null
          sync_released_by?: string | null
          sync_released_phone?: string | null
          updated_at?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_accounts_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      wa_entry_link_clicks: {
        Row: {
          clicked_at: string
          clicks: number
          group_id: string
          id: number
          is_bot: boolean
          rotation_id: string
          workspace_id: string
        }
        Insert: {
          clicked_at: string
          clicks?: number
          group_id: string
          id?: number
          is_bot: boolean
          rotation_id: string
          workspace_id: string
        }
        Update: {
          clicked_at?: string
          clicks?: number
          group_id?: string
          id?: number
          is_bot?: boolean
          rotation_id?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_entry_link_clicks_group_fkey"
            columns: ["group_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_groups"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "wa_entry_link_clicks_rotation_fkey"
            columns: ["rotation_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_rotations"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      wa_group_activity: {
        Row: {
          day: string
          first_at: string
          group_id: string
          last_at: string
          messages: number
          name: string | null
          participant_jid: string
          phone: string | null
          votes: number
          workspace_id: string
        }
        Insert: {
          day: string
          first_at: string
          group_id: string
          last_at: string
          messages?: number
          name?: string | null
          participant_jid: string
          phone?: string | null
          votes?: number
          workspace_id: string
        }
        Update: {
          day?: string
          first_at?: string
          group_id?: string
          last_at?: string
          messages?: number
          name?: string | null
          participant_jid?: string
          phone?: string | null
          votes?: number
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_group_activity_group_fkey"
            columns: ["group_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_groups"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      wa_group_broadcast_sends: {
        Row: {
          attempt_token: string | null
          broadcast_id: string
          error_code: string | null
          error_detail: string | null
          group_id: string
          id: number
          part: string
          position: number
          provider_message_id: string | null
          sending_at: string | null
          sent_at: string | null
          status: string
          updated_at: string
          workspace_id: string
        }
        Insert: {
          attempt_token?: string | null
          broadcast_id: string
          error_code?: string | null
          error_detail?: string | null
          group_id: string
          id?: number
          part: string
          position: number
          provider_message_id?: string | null
          sending_at?: string | null
          sent_at?: string | null
          status?: string
          updated_at?: string
          workspace_id: string
        }
        Update: {
          attempt_token?: string | null
          broadcast_id?: string
          error_code?: string | null
          error_detail?: string | null
          group_id?: string
          id?: number
          part?: string
          position?: number
          provider_message_id?: string | null
          sending_at?: string | null
          sent_at?: string | null
          status?: string
          updated_at?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_group_broadcast_sends_broadcast_fkey"
            columns: ["broadcast_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_group_broadcasts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "wa_group_broadcast_sends_group_fkey"
            columns: ["group_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_groups"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      wa_group_broadcasts: {
        Row: {
          canceled_at: string | null
          created_at: string
          created_by: string | null
          created_by_email: string | null
          failed_reason: string | null
          finished_at: string | null
          group_count: number
          id: string
          media_asset_id: string | null
          mention_all: boolean
          pause_reason: string | null
          poll_multi: boolean
          poll_options: string[] | null
          poll_question: string | null
          revision: number
          scheduled_at: string
          sender_phone: string
          started_at: string | null
          status: string
          text: string | null
          updated_at: string
          utm: Json | null
          wa_account_id: string
          workspace_id: string
        }
        Insert: {
          canceled_at?: string | null
          created_at?: string
          created_by?: string | null
          created_by_email?: string | null
          failed_reason?: string | null
          finished_at?: string | null
          group_count: number
          id?: string
          media_asset_id?: string | null
          mention_all?: boolean
          pause_reason?: string | null
          poll_multi?: boolean
          poll_options?: string[] | null
          poll_question?: string | null
          revision?: number
          scheduled_at: string
          sender_phone: string
          started_at?: string | null
          status?: string
          text?: string | null
          updated_at?: string
          utm?: Json | null
          wa_account_id: string
          workspace_id: string
        }
        Update: {
          canceled_at?: string | null
          created_at?: string
          created_by?: string | null
          created_by_email?: string | null
          failed_reason?: string | null
          finished_at?: string | null
          group_count?: number
          id?: string
          media_asset_id?: string | null
          mention_all?: boolean
          pause_reason?: string | null
          poll_multi?: boolean
          poll_options?: string[] | null
          poll_question?: string | null
          revision?: number
          scheduled_at?: string
          sender_phone?: string
          started_at?: string | null
          status?: string
          text?: string | null
          updated_at?: string
          utm?: Json | null
          wa_account_id?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_group_broadcasts_account_fkey"
            columns: ["wa_account_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_accounts"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      wa_group_campaign_steps: {
        Row: {
          body: string | null
          broadcast_id: string | null
          campaign_id: string
          created_at: string
          id: string
          kind: string
          media_asset_id: string | null
          mention_all: boolean
          poll_multi: boolean
          poll_options: string[] | null
          poll_question: string | null
          send_at: string
          status: string
          updated_at: string
          workspace_id: string
        }
        Insert: {
          body?: string | null
          broadcast_id?: string | null
          campaign_id: string
          created_at?: string
          id?: string
          kind: string
          media_asset_id?: string | null
          mention_all?: boolean
          poll_multi?: boolean
          poll_options?: string[] | null
          poll_question?: string | null
          send_at: string
          status?: string
          updated_at?: string
          workspace_id: string
        }
        Update: {
          body?: string | null
          broadcast_id?: string | null
          campaign_id?: string
          created_at?: string
          id?: string
          kind?: string
          media_asset_id?: string | null
          mention_all?: boolean
          poll_multi?: boolean
          poll_options?: string[] | null
          poll_question?: string | null
          send_at?: string
          status?: string
          updated_at?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_group_campaign_steps_broadcast_id_fkey"
            columns: ["broadcast_id"]
            isOneToOne: true
            referencedRelation: "wa_group_broadcasts"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "wa_group_campaign_steps_campaign_fkey"
            columns: ["campaign_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_group_campaigns"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      wa_group_campaigns: {
        Row: {
          archived_at: string | null
          created_at: string
          created_by: string | null
          draft_revision: number
          group_ids: string[]
          id: string
          name: string
          rotation_id: string | null
          status: string
          updated_at: string
          utm: Json | null
          wa_account_id: string
          workspace_id: string
        }
        Insert: {
          archived_at?: string | null
          created_at?: string
          created_by?: string | null
          draft_revision?: number
          group_ids: string[]
          id?: string
          name: string
          rotation_id?: string | null
          status?: string
          updated_at?: string
          utm?: Json | null
          wa_account_id: string
          workspace_id: string
        }
        Update: {
          archived_at?: string | null
          created_at?: string
          created_by?: string | null
          draft_revision?: number
          group_ids?: string[]
          id?: string
          name?: string
          rotation_id?: string | null
          status?: string
          updated_at?: string
          utm?: Json | null
          wa_account_id?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_group_campaigns_account_fkey"
            columns: ["wa_account_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_accounts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "wa_group_campaigns_rotation_fkey"
            columns: ["rotation_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_rotations"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      wa_group_capture: {
        Row: {
          id: boolean
          messages_enabled: boolean
          updated_at: string
        }
        Insert: {
          id?: boolean
          messages_enabled?: boolean
          updated_at?: string
        }
        Update: {
          id?: boolean
          messages_enabled?: boolean
          updated_at?: string
        }
        Relationships: []
      }
      wa_group_create_attempts: {
        Row: {
          attempted_at: string
          id: number
          rotation_group_id: string | null
          wa_account_id: string
          workspace_id: string
        }
        Insert: {
          attempted_at?: string
          id?: number
          rotation_group_id?: string | null
          wa_account_id: string
          workspace_id: string
        }
        Update: {
          attempted_at?: string
          id?: number
          rotation_group_id?: string | null
          wa_account_id?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_group_create_attempts_account_fkey"
            columns: ["wa_account_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_accounts"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      wa_group_create_gate: {
        Row: {
          id: boolean
          mode: string
          updated_at: string
        }
        Insert: {
          id?: boolean
          mode?: string
          updated_at?: string
        }
        Update: {
          id?: boolean
          mode?: string
          updated_at?: string
        }
        Relationships: []
      }
      wa_group_events: {
        Row: {
          action: string
          author_jid: string | null
          contact_id: string | null
          created_at: string
          group_id: string
          id: number
          occurred_at: string
          participant_jid: string
          phone: string | null
          webhook_event_id: number | null
          workspace_id: string
        }
        Insert: {
          action: string
          author_jid?: string | null
          contact_id?: string | null
          created_at?: string
          group_id: string
          id?: number
          occurred_at: string
          participant_jid: string
          phone?: string | null
          webhook_event_id?: number | null
          workspace_id: string
        }
        Update: {
          action?: string
          author_jid?: string | null
          contact_id?: string | null
          created_at?: string
          group_id?: string
          id?: number
          occurred_at?: string
          participant_jid?: string
          phone?: string | null
          webhook_event_id?: number | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_group_events_contact_fkey"
            columns: ["contact_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "wa_group_events_group_fkey"
            columns: ["group_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_groups"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      wa_group_participants: {
        Row: {
          admin_event_at: string | null
          changed_at: string
          changed_pos: number | null
          contact_id: string | null
          group_id: string
          is_admin: boolean
          is_base: boolean
          joined_at: string | null
          left_at: string | null
          name: string | null
          participant_jid: string
          phone: string | null
          workspace_id: string
        }
        Insert: {
          admin_event_at?: string | null
          changed_at: string
          changed_pos?: number | null
          contact_id?: string | null
          group_id: string
          is_admin?: boolean
          is_base?: boolean
          joined_at?: string | null
          left_at?: string | null
          name?: string | null
          participant_jid: string
          phone?: string | null
          workspace_id: string
        }
        Update: {
          admin_event_at?: string | null
          changed_at?: string
          changed_pos?: number | null
          contact_id?: string | null
          group_id?: string
          is_admin?: boolean
          is_base?: boolean
          joined_at?: string | null
          left_at?: string | null
          name?: string | null
          participant_jid?: string
          phone?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_group_participants_contact_fkey"
            columns: ["contact_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "wa_group_participants_group_fkey"
            columns: ["group_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_groups"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      wa_group_poll_votes: {
        Row: {
          broadcast_id: string
          created_at: string
          group_id: string
          id: number
          options: string[]
          received_at: string | null
          send_id: number
          updated_at: string
          voted_at: string
          voter_hash: string
          voter_jid: string | null
          voter_name: string | null
          voter_phone: string | null
          webhook_event_id: number | null
          workspace_id: string
        }
        Insert: {
          broadcast_id: string
          created_at?: string
          group_id: string
          id?: number
          options?: string[]
          received_at?: string | null
          send_id: number
          updated_at?: string
          voted_at: string
          voter_hash: string
          voter_jid?: string | null
          voter_name?: string | null
          voter_phone?: string | null
          webhook_event_id?: number | null
          workspace_id: string
        }
        Update: {
          broadcast_id?: string
          created_at?: string
          group_id?: string
          id?: number
          options?: string[]
          received_at?: string | null
          send_id?: number
          updated_at?: string
          voted_at?: string
          voter_hash?: string
          voter_jid?: string | null
          voter_name?: string | null
          voter_phone?: string | null
          webhook_event_id?: number | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_group_poll_votes_broadcast_fkey"
            columns: ["broadcast_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_group_broadcasts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "wa_group_poll_votes_send_id_fkey"
            columns: ["send_id"]
            isOneToOne: false
            referencedRelation: "wa_group_broadcast_sends"
            referencedColumns: ["id"]
          },
        ]
      }
      wa_group_send_gate: {
        Row: {
          audio_mode: string
          id: boolean
          mention_mode: string
          mode: string
          updated_at: string
        }
        Insert: {
          audio_mode?: string
          id?: boolean
          mention_mode?: string
          mode?: string
          updated_at?: string
        }
        Update: {
          audio_mode?: string
          id?: boolean
          mention_mode?: string
          mode?: string
          updated_at?: string
        }
        Relationships: []
      }
      wa_groups: {
        Row: {
          announce: boolean | null
          created_at: string
          group_jid: string
          id: string
          members_synced_at: string | null
          picture_key: string | null
          picture_path: string | null
          picture_url: string | null
          self_is_admin: boolean | null
          self_is_member: boolean | null
          size: number | null
          subject: string | null
          synced_at: string | null
          updated_at: string
          wa_account_id: string
          workspace_id: string
        }
        Insert: {
          announce?: boolean | null
          created_at?: string
          group_jid: string
          id?: string
          members_synced_at?: string | null
          picture_key?: string | null
          picture_path?: string | null
          picture_url?: string | null
          self_is_admin?: boolean | null
          self_is_member?: boolean | null
          size?: number | null
          subject?: string | null
          synced_at?: string | null
          updated_at?: string
          wa_account_id: string
          workspace_id: string
        }
        Update: {
          announce?: boolean | null
          created_at?: string
          group_jid?: string
          id?: string
          members_synced_at?: string | null
          picture_key?: string | null
          picture_path?: string | null
          picture_url?: string | null
          self_is_admin?: boolean | null
          self_is_member?: boolean | null
          size?: number | null
          subject?: string | null
          synced_at?: string | null
          updated_at?: string
          wa_account_id?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_groups_account_fkey"
            columns: ["wa_account_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_accounts"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      wa_launch_manuals: {
        Row: {
          activated_at: string | null
          body: string
          created_at: string
          created_by: string | null
          id: string
          is_active: boolean
          params: Json
          version: number
        }
        Insert: {
          activated_at?: string | null
          body: string
          created_at?: string
          created_by?: string | null
          id?: string
          is_active?: boolean
          params: Json
          version: number
        }
        Update: {
          activated_at?: string | null
          body?: string
          created_at?: string
          created_by?: string | null
          id?: string
          is_active?: boolean
          params?: Json
          version?: number
        }
        Relationships: []
      }
      wa_link_clicks: {
        Row: {
          clicked_at: string
          clicks: number
          code: string
          id: number
          is_bot: boolean
          workspace_id: string
        }
        Insert: {
          clicked_at?: string
          clicks?: number
          code: string
          id?: number
          is_bot: boolean
          workspace_id: string
        }
        Update: {
          clicked_at?: string
          clicks?: number
          code?: string
          id?: number
          is_bot?: boolean
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_link_clicks_code_fkey"
            columns: ["code"]
            isOneToOne: false
            referencedRelation: "wa_tracked_links"
            referencedColumns: ["code"]
          },
        ]
      }
      wa_results_link_hits: {
        Row: {
          hits: number
          link_id: string
          minute: string
        }
        Insert: {
          hits: number
          link_id: string
          minute: string
        }
        Update: {
          hits?: number
          link_id?: string
          minute?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_results_link_hits_link_id_fkey"
            columns: ["link_id"]
            isOneToOne: false
            referencedRelation: "wa_results_links"
            referencedColumns: ["id"]
          },
        ]
      }
      wa_results_links: {
        Row: {
          campaign_id: string | null
          created_at: string
          created_by: string | null
          email_campaign_id: string | null
          expires_at: string
          id: string
          kind: string
          report_campaign_ids: string[] | null
          report_from: string | null
          report_group_ids: string[] | null
          report_to: string | null
          revoked_at: string | null
          token_hash: string
          workspace_id: string
        }
        Insert: {
          campaign_id?: string | null
          created_at?: string
          created_by?: string | null
          email_campaign_id?: string | null
          expires_at: string
          id?: string
          kind?: string
          report_campaign_ids?: string[] | null
          report_from?: string | null
          report_group_ids?: string[] | null
          report_to?: string | null
          revoked_at?: string | null
          token_hash: string
          workspace_id: string
        }
        Update: {
          campaign_id?: string | null
          created_at?: string
          created_by?: string | null
          email_campaign_id?: string | null
          expires_at?: string
          id?: string
          kind?: string
          report_campaign_ids?: string[] | null
          report_from?: string | null
          report_group_ids?: string[] | null
          report_to?: string | null
          revoked_at?: string | null
          token_hash?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_results_links_campaign_fkey"
            columns: ["campaign_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_group_campaigns"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "wa_results_links_email_campaign_fkey"
            columns: ["email_campaign_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "email_campaigns"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      wa_rotation_groups: {
        Row: {
          adopted: boolean
          attempt_at: string | null
          counted_at: string | null
          create_token: string | null
          created_at: string
          edit_rule_done_at: string | null
          error_code: string | null
          group_id: string | null
          human_clicks: number
          id: string
          invite_checked_at: string | null
          invite_code: string | null
          members: number | null
          picture_done_at: string | null
          picture_tries: number
          position: number
          ready_at: string | null
          reserved_at: string
          rotation_id: string
          send_rule_done_at: string | null
          state: string
          subject: string
          sync_seen_at: string | null
          unknown_syncs: number
          updated_at: string
          wa_account_id: string
          workspace_id: string
        }
        Insert: {
          adopted?: boolean
          attempt_at?: string | null
          counted_at?: string | null
          create_token?: string | null
          created_at?: string
          edit_rule_done_at?: string | null
          error_code?: string | null
          group_id?: string | null
          human_clicks?: number
          id?: string
          invite_checked_at?: string | null
          invite_code?: string | null
          members?: number | null
          picture_done_at?: string | null
          picture_tries?: number
          position: number
          ready_at?: string | null
          reserved_at?: string
          rotation_id: string
          send_rule_done_at?: string | null
          state?: string
          subject: string
          sync_seen_at?: string | null
          unknown_syncs?: number
          updated_at?: string
          wa_account_id: string
          workspace_id: string
        }
        Update: {
          adopted?: boolean
          attempt_at?: string | null
          counted_at?: string | null
          create_token?: string | null
          created_at?: string
          edit_rule_done_at?: string | null
          error_code?: string | null
          group_id?: string | null
          human_clicks?: number
          id?: string
          invite_checked_at?: string | null
          invite_code?: string | null
          members?: number | null
          picture_done_at?: string | null
          picture_tries?: number
          position?: number
          ready_at?: string | null
          reserved_at?: string
          rotation_id?: string
          send_rule_done_at?: string | null
          state?: string
          subject?: string
          sync_seen_at?: string | null
          unknown_syncs?: number
          updated_at?: string
          wa_account_id?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_rotation_groups_account_fkey"
            columns: ["wa_account_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_accounts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "wa_rotation_groups_group_fkey"
            columns: ["group_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_groups"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "wa_rotation_groups_rotation_fkey"
            columns: ["rotation_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_rotations"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      wa_rotations: {
        Row: {
          created_at: string
          created_by: string | null
          current_position: number | null
          daily_max: number
          description: string | null
          entry_code: string
          id: string
          kind: string
          member_limit: number
          name_base: string
          only_admins_edit: boolean
          only_admins_send: boolean
          picture_asset_id: string | null
          precreate_pct: number
          status: string
          support_account_id: string | null
          support_phone: string | null
          updated_at: string
          wa_account_id: string
          workspace_id: string
        }
        Insert: {
          created_at?: string
          created_by?: string | null
          current_position?: number | null
          daily_max?: number
          description?: string | null
          entry_code: string
          id?: string
          kind?: string
          member_limit?: number
          name_base: string
          only_admins_edit?: boolean
          only_admins_send?: boolean
          picture_asset_id?: string | null
          precreate_pct?: number
          status?: string
          support_account_id?: string | null
          support_phone?: string | null
          updated_at?: string
          wa_account_id: string
          workspace_id: string
        }
        Update: {
          created_at?: string
          created_by?: string | null
          current_position?: number | null
          daily_max?: number
          description?: string | null
          entry_code?: string
          id?: string
          kind?: string
          member_limit?: number
          name_base?: string
          only_admins_edit?: boolean
          only_admins_send?: boolean
          picture_asset_id?: string | null
          precreate_pct?: number
          status?: string
          support_account_id?: string | null
          support_phone?: string | null
          updated_at?: string
          wa_account_id?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_rotations_account_fkey"
            columns: ["wa_account_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_accounts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "wa_rotations_picture_asset_id_fkey"
            columns: ["picture_asset_id"]
            isOneToOne: false
            referencedRelation: "flow_assets"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "wa_rotations_support_fkey"
            columns: ["support_account_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_accounts"
            referencedColumns: ["id", "workspace_id"]
          },
        ]
      }
      wa_tracked_links: {
        Row: {
          broadcast_id: string
          code: string
          created_at: string
          group_id: string
          position: number
          redirect_url: string | null
          send_id: number
          target_url: string
          workspace_id: string
        }
        Insert: {
          broadcast_id: string
          code: string
          created_at?: string
          group_id: string
          position: number
          redirect_url?: string | null
          send_id: number
          target_url: string
          workspace_id: string
        }
        Update: {
          broadcast_id?: string
          code?: string
          created_at?: string
          group_id?: string
          position?: number
          redirect_url?: string | null
          send_id?: number
          target_url?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "wa_tracked_links_broadcast_fkey"
            columns: ["broadcast_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_group_broadcasts"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "wa_tracked_links_group_fkey"
            columns: ["group_id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "wa_groups"
            referencedColumns: ["id", "workspace_id"]
          },
          {
            foreignKeyName: "wa_tracked_links_send_id_fkey"
            columns: ["send_id"]
            isOneToOne: false
            referencedRelation: "wa_group_broadcast_sends"
            referencedColumns: ["id"]
          },
        ]
      }
      webhook_events: {
        Row: {
          event_id: string
          id: number
          payload: Json
          processed_at: string | null
          provider: string
          reason: string | null
          received_at: string
          status: string
        }
        Insert: {
          event_id: string
          id?: number
          payload: Json
          processed_at?: string | null
          provider: string
          reason?: string | null
          received_at?: string
          status?: string
        }
        Update: {
          event_id?: string
          id?: number
          payload?: Json
          processed_at?: string | null
          provider?: string
          reason?: string | null
          received_at?: string
          status?: string
        }
        Relationships: []
      }
      wolf_staff: {
        Row: {
          blocked_at: string | null
          blocked_by: string | null
          blocked_reason: string | null
          created_at: string
          email: string
          updated_at: string
          user_id: string
          verified_at: string | null
        }
        Insert: {
          blocked_at?: string | null
          blocked_by?: string | null
          blocked_reason?: string | null
          created_at?: string
          email: string
          updated_at?: string
          user_id: string
          verified_at?: string | null
        }
        Update: {
          blocked_at?: string | null
          blocked_by?: string | null
          blocked_reason?: string | null
          created_at?: string
          email?: string
          updated_at?: string
          user_id?: string
          verified_at?: string | null
        }
        Relationships: []
      }
      wolf_staff_alerts: {
        Row: {
          created_at: string
          email_domain: string
          email_hash: string
          id: number
          kind: string
        }
        Insert: {
          created_at?: string
          email_domain: string
          email_hash: string
          id?: never
          kind: string
        }
        Update: {
          created_at?: string
          email_domain?: string
          email_hash?: string
          id?: never
          kind?: string
        }
        Relationships: []
      }
      wolf_staff_codes: {
        Row: {
          attempts: number
          code_hash: string
          created_at: string
          expires_at: string
          id: string
          used_at: string | null
          user_id: string
        }
        Insert: {
          attempts?: number
          code_hash: string
          created_at?: string
          expires_at: string
          id?: string
          used_at?: string | null
          user_id: string
        }
        Update: {
          attempts?: number
          code_hash?: string
          created_at?: string
          expires_at?: string
          id?: string
          used_at?: string | null
          user_id?: string
        }
        Relationships: []
      }
      wolf_staff_events: {
        Row: {
          action: string
          actor_id: string | null
          created_at: string
          id: number
          reason: string
          user_id: string
        }
        Insert: {
          action: string
          actor_id?: string | null
          created_at?: string
          id?: never
          reason: string
          user_id: string
        }
        Update: {
          action?: string
          actor_id?: string | null
          created_at?: string
          id?: never
          reason?: string
          user_id?: string
        }
        Relationships: []
      }
      workspace_access_log: {
        Row: {
          action: string
          at: string
          id: number
          target_user_id: string | null
          user_id: string | null
          workspace_id: string
        }
        Insert: {
          action: string
          at?: string
          id?: never
          target_user_id?: string | null
          user_id?: string | null
          workspace_id: string
        }
        Update: {
          action?: string
          at?: string
          id?: never
          target_user_id?: string | null
          user_id?: string | null
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "workspace_access_log_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      workspace_deletions: {
        Row: {
          attempts: number
          claim_token: string | null
          finished_at: string | null
          id: string
          last_error: string | null
          locked_at: string | null
          next_run_at: string
          notified_at: string | null
          requested_at: string
          requested_by: string
          requests: number
          status: string
          steps: Json
          updated_at: string
          workspace_id: string
          workspace_name: string
        }
        Insert: {
          attempts?: number
          claim_token?: string | null
          finished_at?: string | null
          id?: string
          last_error?: string | null
          locked_at?: string | null
          next_run_at?: string
          notified_at?: string | null
          requested_at?: string
          requested_by: string
          requests?: number
          status?: string
          steps?: Json
          updated_at?: string
          workspace_id: string
          workspace_name: string
        }
        Update: {
          attempts?: number
          claim_token?: string | null
          finished_at?: string | null
          id?: string
          last_error?: string | null
          locked_at?: string | null
          next_run_at?: string
          notified_at?: string | null
          requested_at?: string
          requested_by?: string
          requests?: number
          status?: string
          steps?: Json
          updated_at?: string
          workspace_id?: string
          workspace_name?: string
        }
        Relationships: []
      }
      workspace_slug_tombstones: {
        Row: {
          deleted_at: string
          slug: string
        }
        Insert: {
          deleted_at?: string
          slug: string
        }
        Update: {
          deleted_at?: string
          slug?: string
        }
        Relationships: []
      }
      workspace_slugs: {
        Row: {
          created_at: string
          is_current: boolean
          slug: string
          workspace_id: string
        }
        Insert: {
          created_at?: string
          is_current?: boolean
          slug: string
          workspace_id: string
        }
        Update: {
          created_at?: string
          is_current?: boolean
          slug?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "workspace_slugs_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      workspace_utm: {
        Row: {
          email_medium: string
          email_source: string
          enabled: boolean
          instagram_medium: string
          instagram_source: string
          updated_at: string
          updated_by: string | null
          whatsapp_medium: string
          whatsapp_source: string
          workspace_id: string
        }
        Insert: {
          email_medium?: string
          email_source?: string
          enabled?: boolean
          instagram_medium?: string
          instagram_source?: string
          updated_at?: string
          updated_by?: string | null
          whatsapp_medium?: string
          whatsapp_source?: string
          workspace_id: string
        }
        Update: {
          email_medium?: string
          email_source?: string
          enabled?: boolean
          instagram_medium?: string
          instagram_source?: string
          updated_at?: string
          updated_by?: string | null
          whatsapp_medium?: string
          whatsapp_source?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "workspace_utm_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: true
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      workspaces: {
        Row: {
          archived_at: string | null
          created_at: string
          created_by: string | null
          delete_requested_at: string | null
          id: string
          name: string
          timezone: string
        }
        Insert: {
          archived_at?: string | null
          created_at?: string
          created_by?: string | null
          delete_requested_at?: string | null
          id?: string
          name: string
          timezone?: string
        }
        Update: {
          archived_at?: string | null
          created_at?: string
          created_by?: string | null
          delete_requested_at?: string | null
          id?: string
          name?: string
          timezone?: string
        }
        Relationships: []
      }
    }
    Views: {
      flows_overview: {
        Row: {
          active_version_id: string | null
          completed_7d: number | null
          id: string | null
          name: string | null
          runs_7d: number | null
          status: string | null
          updated_at: string | null
          workspace_id: string | null
        }
        Relationships: [
          {
            foreignKeyName: "flows_active_version_fkey"
            columns: ["active_version_id", "id", "workspace_id"]
            isOneToOne: false
            referencedRelation: "flow_versions"
            referencedColumns: ["id", "flow_id", "workspace_id"]
          },
          {
            foreignKeyName: "flows_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
    }
    Functions: {
      accept_wa_private_send_risk: {
        Args: { p_terms_version: string; p_wa_account_id: string }
        Returns: boolean
      }
      acquire_run: {
        Args: { p_claim_token: string; p_job_id: number; p_run_id: string }
        Returns: boolean
      }
      actor_has_role: {
        Args: { p_actor: string; p_roles: string[]; p_workspace_id: string }
        Returns: boolean
      }
      actor_workspace_access: {
        Args: { p_actor: string; p_workspace_id: string }
        Returns: Json
      }
      add_contact_tag: {
        Args: { p_contact_id: string; p_tag_id: string }
        Returns: boolean
      }
      advance_message_wait: {
        Args: {
          p_claim_token: string
          p_input: string
          p_job_id: number
          p_mark: string
          p_node_id: string
          p_run_id: string
          p_targets: Json
        }
        Returns: Json
      }
      advance_run: {
        Args: {
          p_claim_token: string
          p_error: string
          p_expected_node_id: string
          p_job_id: number
          p_next_node_id: string
          p_next_run_at: string
          p_run_id: string
          p_run_status: string
          p_step_status: string
          p_waiting_until: string
        }
        Returns: boolean
      }
      ai_active_launch_manual: { Args: never; Returns: Json }
      ai_draft_quota_check: {
        Args: { p_workspace_id: string }
        Returns: undefined
      }
      ai_flow_draft_next_stage: {
        Args: { p_claim_token: string; p_draft_id: string; p_job_id: number }
        Returns: string
      }
      ai_launch_manual: { Args: { p_manual_id: string }; Returns: Json }
      apply_flow_action: {
        Args: {
          p_action: Json
          p_claim_token: string
          p_expected_node_id: string
          p_job_id: number
          p_next_node_id: string
          p_run_id: string
        }
        Returns: Json
      }
      apply_manual_send_outcome: {
        Args: {
          p_claim_token: string
          p_job_id: number
          p_message_id: string
          p_outcome: Json
        }
        Returns: Json
      }
      apply_public_reply_outcome: {
        Args: {
          p_claim_token: string
          p_expected_node_id: string
          p_job_id: number
          p_outcome: Json
          p_public_reply_id: string
          p_run_id: string
        }
        Returns: Json
      }
      apply_send_outcome: {
        Args: {
          p_claim_token: string
          p_expected_node_id: string
          p_job_id: number
          p_message_id: string
          p_outcome: Json
          p_run_id: string
        }
        Returns: Json
      }
      apply_wa_group_activity: {
        Args: {
          p_account_id: string
          p_at: string
          p_group_jid: string
          p_jid: string
          p_kind: string
          p_name: string
          p_phone: string
          p_workspace_id: string
        }
        Returns: string
      }
      apply_wa_group_created: {
        Args: {
          p_code: string
          p_group_jid: string
          p_outcome: string
          p_rotation_group_id: string
          p_token: string
          p_workspace_id: string
        }
        Returns: string
      }
      apply_wa_group_members: {
        Args: {
          p_group_id: string
          p_last: boolean
          p_participants: Json
          p_sync_started_at: string
        }
        Returns: Json
      }
      apply_wa_group_send_outcome: {
        Args: {
          p_attempt_token: string
          p_error_code: string
          p_error_detail: string
          p_outcome: string
          p_provider_message_id: string
          p_send_id: number
        }
        Returns: string
      }
      apply_wa_group_sync: {
        Args: { p_groups: Json; p_wa_account_id: string }
        Returns: Json
      }
      apply_wa_poll_vote: {
        Args: {
          p_account_id: string
          p_data: Json
          p_received_at: string
          p_workspace_id: string
        }
        Returns: string
      }
      apply_wa_rotation_step: {
        Args: {
          p_invite_code?: string
          p_rotation_group_id: string
          p_step: string
          p_workspace_id: string
        }
        Returns: string
      }
      begin_wa_account_action: {
        Args: {
          p_action: string
          p_wa_account_id: string
          p_workspace_id: string
        }
        Returns: Json
      }
      bind_next_trigger: {
        Args: {
          p_media_id: string
          p_trigger_id: string
          p_workspace_id: string
        }
        Returns: Json
      }
      campaign_revenue_core: {
        Args: { p_id: string; p_kind: string; p_workspace_id: string }
        Returns: Json
      }
      campaign_utm_set: {
        Args: { p_id: string; p_kind: string; p_utm: Json }
        Returns: Json
      }
      cancel_wa_group_broadcast: {
        Args: { p_broadcast_id: string }
        Returns: string
      }
      claim_ai_flow_draft: {
        Args: { p_draft_id: string }
        Returns: {
          attempts: number
          claim_token: string | null
          created_at: string
          dedupe_key: string | null
          id: number
          kind: string
          last_error: string | null
          locked_at: string | null
          max_attempts: number
          next_run_at: string
          payload: Json
          status: string
          updated_at: string
          workspace_id: string | null
        }[]
        SetofOptions: {
          from: "*"
          to: "jobs"
          isOneToOne: false
          isSetofReturn: true
        }
      }
      claim_figma_import: {
        Args: { p_import_id: string }
        Returns: {
          attempts: number
          claim_token: string | null
          created_at: string
          dedupe_key: string | null
          id: number
          kind: string
          last_error: string | null
          locked_at: string | null
          max_attempts: number
          next_run_at: string
          payload: Json
          status: string
          updated_at: string
          workspace_id: string | null
        }[]
        SetofOptions: {
          from: "*"
          to: "jobs"
          isOneToOne: false
          isSetofReturn: true
        }
      }
      claim_ig_account_profile_refresh: {
        Args: {
          p_expected_issued_at: string
          p_ig_account_id: string
          p_workspace_id?: string
        }
        Returns: boolean
      }
      claim_jobs: {
        Args: { p_kinds: string[]; p_limit?: number; p_per_workspace?: number }
        Returns: {
          attempts: number
          claim_token: string | null
          created_at: string
          dedupe_key: string | null
          id: number
          kind: string
          last_error: string | null
          locked_at: string | null
          max_attempts: number
          next_run_at: string
          payload: Json
          status: string
          updated_at: string
          workspace_id: string | null
        }[]
        SetofOptions: {
          from: "*"
          to: "jobs"
          isOneToOne: false
          isSetofReturn: true
        }
      }
      claim_outbound_send: {
        Args: { p_claim_token: string; p_job_id: number; p_message_id: string }
        Returns: boolean
      }
      claim_outbound_send_until: {
        Args: {
          p_claim_token: string
          p_job_id: number
          p_message_id: string
          p_not_after: string
          p_slot_ig_account_id: string
        }
        Returns: Json
      }
      claim_public_reply: {
        Args: {
          p_claim_token: string
          p_job_id: number
          p_public_reply_id: string
        }
        Returns: boolean
      }
      claim_wa_group_create: {
        Args: { p_rotation_group_id: string; p_workspace_id: string }
        Returns: Json
      }
      claim_wa_group_send: {
        Args: {
          p_claim_token: string
          p_job_id: number
          p_wa_account_id: string
        }
        Returns: Json
      }
      cleanup_mw_cron_history: { Args: never; Returns: number }
      confirm_send_by_reply: {
        Args: {
          p_claim_token: string
          p_job_id: number
          p_message_id: string
          p_node_id: string
          p_on_reply: Json
          p_run_id: string
          p_targets: Json
          p_via_private_reply: boolean
        }
        Returns: Json
      }
      contact_email_review_confirm: {
        Args: { p_contact_id: string; p_workspace_id: string }
        Returns: boolean
      }
      contact_import_access: {
        Args: { p_workspace_id: string }
        Returns: string
      }
      contact_import_issue_lines: {
        Args: { p_import_id: string }
        Returns: Json
      }
      contact_import_new_tags: {
        Args: { p_tags: string[]; p_workspace_id: string }
        Returns: string[]
      }
      contact_import_preview: {
        Args: { p_rows: Json; p_workspace_id: string }
        Returns: Json
      }
      contact_import_report: { Args: { p_import_id: string }; Returns: Json }
      contact_import_resolve: {
        Args: { p_email: string; p_phone: string; p_workspace_id: string }
        Returns: {
          by_phone: boolean
          contact_id: string
          contact_phone: string
          outcome: string
        }[]
      }
      contact_import_retention_done: {
        Args: { p_import_id: string; p_kind: string; p_workspace_id: string }
        Returns: string
      }
      contact_import_retention_due: {
        Args: { p_limit: number }
        Returns: {
          import_id: string
          kind: string
          workspace_id: string
        }[]
      }
      contact_import_workspace: {
        Args: { p_import_id: string }
        Returns: string
      }
      contacts_list: {
        Args: {
          p_channel?: string
          p_cursor?: string
          p_email_status?: string[]
          p_search?: string
          p_tag_ids?: string[]
          p_workspace_id: string
        }
        Returns: Json
      }
      conversation_origin: {
        Args: {
          p_contact_id: string
          p_ig_account_id: string
          p_workspace_id: string
        }
        Returns: Json
      }
      conversation_tab: {
        Args: {
          p_assigned_to: string
          p_automation_paused: boolean
          p_lead_engaged_at: string
          p_status: string
        }
        Returns: string
      }
      conversations_list: {
        Args: {
          p_account_id?: string
          p_cursor?: string
          p_flow_id?: string
          p_media_id?: string
          p_search?: string
          p_tab?: string
          p_tag_ids?: string[]
          p_workspace_id: string
        }
        Returns: Json
      }
      create_ai_draft_flow: {
        Args: {
          p_claim_token: string
          p_draft_id: string
          p_graph: Json
          p_job_id: number
          p_name: string
          p_tokens_in: number
          p_tokens_out: number
        }
        Returns: string
      }
      create_ai_wa_campaign: {
        Args: {
          p_claim_token: string
          p_draft_id: string
          p_job_id: number
          p_page_status: string
          p_payload: Json
          p_tokens_in: number
          p_tokens_out: number
        }
        Returns: string
      }
      create_ai_wa_launch: {
        Args: {
          p_claim_token: string
          p_draft_id: string
          p_job_id: number
          p_payload: Json
          p_tokens_in: number
          p_tokens_out: number
        }
        Returns: string
      }
      create_contact_import: {
        Args: {
          p_encoding: string
          p_file_name: string
          p_file_sha256: string
          p_file_size: number
          p_mapping: Json
          p_total_rows: number
          p_workspace_id: string
        }
        Returns: string
      }
      create_flow: {
        Args: { p_name: string; p_workspace_id: string }
        Returns: string
      }
      create_outbound_message: {
        Args: {
          p_attachments: Json
          p_body: string
          p_claim_token: string
          p_job_id: number
          p_node_id: string
          p_run_id: string
        }
        Returns: Json
      }
      create_public_reply: {
        Args: {
          p_body: string
          p_claim_token: string
          p_job_id: number
          p_node_id: string
          p_run_id: string
        }
        Returns: Json
      }
      create_tag: {
        Args: { p_name: string; p_workspace_id: string }
        Returns: string
      }
      create_wa_group_broadcast: {
        Args: {
          p_group_ids: string[]
          p_media_asset_id?: string
          p_mention_all: boolean
          p_poll_multi?: boolean
          p_poll_options?: string[]
          p_poll_question?: string
          p_scheduled_at: string
          p_text: string
          p_wa_account_id: string
          p_workspace_id: string
        }
        Returns: string
      }
      ct_equal: { Args: { p_a: string; p_b: string }; Returns: boolean }
      current_workspace_ids: { Args: never; Returns: string[] }
      dashboard_kpis: {
        Args: {
          p_account_id?: string
          p_from: string
          p_to: string
          p_tz?: string
          p_workspace_id: string
        }
        Returns: Json
      }
      delete_flow: { Args: { p_flow_id: string }; Returns: boolean }
      delete_tag: { Args: { p_tag_id: string }; Returns: string }
      disconnect_ig_account: {
        Args: { p_ig_account_id: string }
        Returns: Json
      }
      email_asset_mark_uploaded: {
        Args: { p_actor: string; p_id: string; p_workspace_id: string }
        Returns: boolean
      }
      email_asset_reserve: {
        Args: {
          p_actor: string
          p_bytes: number
          p_content_type: string
          p_sha256: string
          p_workspace_id: string
        }
        Returns: {
          id: string
          path: string
          status: string
          uploaded: boolean
        }[]
      }
      email_audience_tags: { Args: { p_workspace_id: string }; Returns: Json }
      email_campaign_audience: {
        Args: {
          p_tag_any: string[]
          p_tag_none: string[]
          p_workspace_id: string
        }
        Returns: {
          contact_id: string
          email: string
          verdict: string
        }[]
      }
      email_campaign_audience_list: {
        Args: {
          p_after?: string
          p_limit?: number
          p_search?: string
          p_tag_any: string[]
          p_tag_none: string[]
          p_workspace_id: string
        }
        Returns: Json
      }
      email_campaign_batch_payload: {
        Args: { p_batch_no: number; p_campaign_id: string; p_status: string }
        Returns: Json
      }
      email_campaign_batch_rejected: {
        Args: {
          p_batch_no: number
          p_campaign_id: string
          p_idempotency_key: string
          p_payload_sha256: string
          p_positions: number[]
        }
        Returns: Json
      }
      email_campaign_batch_result: {
        Args: {
          p_batch_no: number
          p_campaign_id: string
          p_error_code: string
          p_idempotency_key: string
          p_outcome: string
          p_payload_sha256: string
          p_resend_ids: Json
        }
        Returns: Json
      }
      email_campaign_cancel: {
        Args: { p_id: string; p_revision: number }
        Returns: Json
      }
      email_campaign_claim_batch: {
        Args: { p_campaign_id: string }
        Returns: Json
      }
      email_campaign_content: { Args: { p_id: string }; Returns: Json }
      email_campaign_delete: {
        Args: { p_id: string; p_revision: number }
        Returns: boolean
      }
      email_campaign_estimate: {
        Args: {
          p_tag_any: string[]
          p_tag_none: string[]
          p_workspace_id: string
        }
        Returns: Json
      }
      email_campaign_exclusions_get: {
        Args: { p_campaign_id: string }
        Returns: Json
      }
      email_campaign_exclusions_set: {
        Args: {
          p_campaign_id: string
          p_contact_ids: string[]
          p_revision: number
        }
        Returns: Json
      }
      email_campaign_finish: { Args: { p_campaign_id: string }; Returns: Json }
      email_campaign_for_user: {
        Args: { p_id: string; p_write: boolean }
        Returns: {
          created_at: string
          created_by: string | null
          deleted_at: string | null
          failed_count: number
          failed_reason: string | null
          finished_at: string | null
          from_local: string
          id: string
          name: string
          pause_reason: string | null
          paused_at: string | null
          preheader: string | null
          recipients_total: number
          reply_to: string | null
          revision: number
          scheduled_at: string | null
          sent_count: number
          skipped_count: number
          started_at: string | null
          status: string
          subject: string | null
          tag_any: string[]
          tag_none: string[]
          template_id: string | null
          unknown_count: number
          updated_at: string
          updated_by: string | null
          utm: Json | null
          workspace_id: string
        }
        SetofOptions: {
          from: "*"
          to: "email_campaigns"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      email_campaign_link_create: {
        Args: { p_campaign_id: string; p_days?: number }
        Returns: Json
      }
      email_campaign_links_list: {
        Args: { p_campaign_id: string }
        Returns: Json
      }
      email_campaign_pause: {
        Args: { p_id: string; p_revision: number }
        Returns: Json
      }
      email_campaign_ranking: {
        Args: {
          p_from: string
          p_order?: string
          p_to: string
          p_workspace_id: string
        }
        Returns: Json
      }
      email_campaign_refresh_counts: {
        Args: { p_campaign_id: string }
        Returns: undefined
      }
      email_campaign_report: {
        Args: {
          p_after?: string
          p_campaign_id: string
          p_limit?: number
          p_workspace_id: string
        }
        Returns: Json
      }
      email_campaign_resume: {
        Args: { p_id: string; p_revision: number }
        Returns: Json
      }
      email_campaign_revenue: {
        Args: { p_campaign_id: string; p_workspace_id: string }
        Returns: Json
      }
      email_campaign_save: {
        Args: {
          p_from_local: string
          p_id: string
          p_name: string
          p_preheader: string
          p_reply_to: string
          p_revision: number
          p_subject: string
          p_tag_any: string[]
          p_tag_none: string[]
          p_template_id: string
          p_workspace_id: string
        }
        Returns: Json
      }
      email_campaign_schedule: {
        Args: {
          p_id: string
          p_local: string
          p_revision: number
          p_timezone: string
        }
        Returns: Json
      }
      email_campaign_start: { Args: { p_campaign_id: string }; Returns: Json }
      email_campaign_stats: { Args: { p_campaign_id: string }; Returns: Json }
      email_campaign_summary: {
        Args: { p_campaign_id: string; p_workspace_id: string }
        Returns: Json
      }
      email_campaign_tags_ok: {
        Args: {
          p_tag_any: string[]
          p_tag_none: string[]
          p_workspace_id: string
        }
        Returns: undefined
      }
      email_campaign_test_prepare: {
        Args: {
          p_campaign_id: string
          p_member_ids: string[]
          p_user_id: string
        }
        Returns: Json
      }
      email_campaign_test_result: {
        Args: { p_error_code: string; p_outcome: string; p_test_id: string }
        Returns: Json
      }
      email_client_report_view: {
        Args: { p_campaign_id: string; p_workspace_id: string }
        Returns: Json
      }
      email_daily_quota: {
        Args: { p_workspace_id: string }
        Returns: {
          cap: number
          used_today: number
        }[]
      }
      email_daily_report: {
        Args: { p_from: string; p_to: string; p_workspace_id: string }
        Returns: Json
      }
      email_domain_access: { Args: { p_workspace_id: string }; Returns: string }
      email_domain_apply_check: {
        Args: {
          p_id: string
          p_records: Json
          p_seen: string
          p_seq?: number
          p_status: string
        }
        Returns: string
      }
      email_domain_attach: {
        Args: {
          p_id: string
          p_records: Json
          p_resend_domain_id: string
          p_status: string
        }
        Returns: boolean
      }
      email_domain_begin_verify: {
        Args: { p_id: string }
        Returns: {
          call_provider: boolean
          status: string
        }[]
      }
      email_domain_check_ticket: { Args: { p_id: string }; Returns: number }
      email_domain_claim_create: { Args: { p_id: string }; Returns: string }
      email_domain_delete: {
        Args: { p_id: string; p_reason: string }
        Returns: boolean
      }
      email_domain_delete_abort: {
        Args: { p_domain_id: string; p_token: string; p_workspace_id: string }
        Returns: boolean
      }
      email_domain_delete_begin: {
        Args: { p_domain_id: string; p_workspace_id: string }
        Returns: string
      }
      email_domain_delete_finish: {
        Args: {
          p_domain_id: string
          p_reason: string
          p_token: string
          p_workspace_id: string
        }
        Returns: boolean
      }
      email_domain_delete_partial: {
        Args: { p_domain_id: string; p_token: string; p_workspace_id: string }
        Returns: boolean
      }
      email_domain_has_live_campaign: {
        Args: { p_domain_id: string }
        Returns: boolean
      }
      email_domain_mark_missing: {
        Args: { p_id: string; p_seen: string }
        Returns: string
      }
      email_domain_mark_verify: { Args: { p_id: string }; Returns: boolean }
      email_domain_reserve: {
        Args: { p_name: string; p_workspace_id: string }
        Returns: {
          id: string
          name: string
          resend_domain_id: string
          status: string
        }[]
      }
      email_domain_reserved_name: { Args: { p_name: string }; Returns: boolean }
      email_domain_set_dmarc: {
        Args: { p_id: string; p_status: string; p_workspace_id: string }
        Returns: string
      }
      email_domain_set_status: {
        Args: {
          p_error: string
          p_id: string
          p_records: Json
          p_status: string
        }
        Returns: boolean
      }
      email_domain_set_tracking: {
        Args: {
          p_click: boolean
          p_id: string
          p_open: boolean
          p_seq?: number
          p_subdomain: string
          p_workspace_id: string
        }
        Returns: string
      }
      email_event_apply: {
        Args: {
          p_bounce_type: string
          p_link_url: string
          p_occurred_at: string
          p_recipient_id: string
          p_svix_id: string
          p_type: string
        }
        Returns: boolean
      }
      email_event_ingest: {
        Args: {
          p_bounce_type: string
          p_link_url: string
          p_occurred_at: string
          p_resend_email_id: string
          p_svix_id: string
          p_type: string
        }
        Returns: string
      }
      email_events_apply_pending: {
        Args: { p_batch_no: number; p_campaign_id: string }
        Returns: number
      }
      email_events_retention: { Args: never; Returns: Json }
      email_is_reserved: { Args: { p_email: string }; Returns: boolean }
      email_is_valid: { Args: { p_email: string }; Returns: boolean }
      email_recipient_variables: {
        Args: {
          p_contact_id: string
          p_variables: string[]
          p_workspace_id: string
        }
        Returns: Json
      }
      email_reputation_trip: {
        Args: { p_workspace_id: string }
        Returns: string
      }
      email_send_allowed: {
        Args: { p_test: boolean; p_workspace_id: string }
        Returns: string
      }
      email_send_gate_set: { Args: { p_mode: string }; Returns: string }
      email_send_release: {
        Args: {
          p_initial_cap?: number
          p_note?: string
          p_released_by: string
          p_workspace_id: string
        }
        Returns: Json
      }
      email_send_revoke: {
        Args: { p_revoked_by: string; p_workspace_id: string }
        Returns: Json
      }
      email_send_status: { Args: { p_workspace_id: string }; Returns: Json }
      email_sender_footer_save: {
        Args: { p_footer_reason: string; p_workspace_id: string }
        Returns: string
      }
      email_sender_lease: {
        Args: { p_owner: string; p_seconds: number }
        Returns: boolean
      }
      email_sender_next: { Args: { p_limit: number }; Returns: Json }
      email_sender_release: { Args: { p_owner: string }; Returns: boolean }
      email_sender_settings_save: {
        Args: {
          p_company_address: string
          p_from_name: string
          p_workspace_id: string
        }
        Returns: boolean
      }
      email_template_access: {
        Args: { p_workspace_id: string }
        Returns: string
      }
      email_template_archive: { Args: { p_id: string }; Returns: boolean }
      email_template_get: { Args: { p_id: string }; Returns: Json }
      email_template_save: {
        Args: {
          p_actor: string
          p_expected_revision: number
          p_html: string
          p_id: string
          p_kind: string
          p_name: string
          p_source: string
          p_text: string
          p_variables: string[]
          p_workspace_id: string
        }
        Returns: {
          id: string
          revision: number
          status: string
        }[]
      }
      email_template_variables_ok: {
        Args: { p_vars: string[] }
        Returns: boolean
      }
      email_templates_list: {
        Args: { p_cursor?: string; p_workspace_id: string }
        Returns: Json
      }
      email_test_members: { Args: { p_workspace_id: string }; Returns: Json }
      email_test_prepare_to: {
        Args: {
          p_campaign_id: string
          p_emails: string[]
          p_template_id: string
          p_user_id: string
        }
        Returns: Json
      }
      email_test_template_prepare: {
        Args: { p_template_id: string; p_user_id: string }
        Returns: Json
      }
      email_unsubscribe: { Args: { p_token_hash: string }; Returns: Json }
      email_unsubscribe_key: { Args: never; Returns: string }
      email_variables_cleanup: { Args: never; Returns: number }
      end_flow_off_wait: {
        Args: {
          p_claim_token: string
          p_expected_node_id: string
          p_job_id: number
          p_run_id: string
        }
        Returns: Json
      }
      end_paused_run: {
        Args: {
          p_claim_token: string
          p_expected_node_id: string
          p_job_id: number
          p_run_id: string
        }
        Returns: Json
      }
      enqueue_email_domain_checks: { Args: never; Returns: number }
      enqueue_flow_resume: {
        Args: { p_webhook_event_id: number }
        Returns: Json
      }
      enqueue_ig_media_sync: { Args: never; Returns: number }
      enqueue_ig_profile_fetch: { Args: never; Returns: number }
      enqueue_ig_token_refresh: { Args: never; Returns: number }
      enqueue_wa_group_members_by_event: {
        Args: { p_group_jid: string; p_instance: string; p_prefix: string }
        Returns: string
      }
      enqueue_wa_group_pictures: {
        Args: { p_wa_account_id: string }
        Returns: number
      }
      enqueue_wa_group_sends: { Args: never; Returns: Json }
      enqueue_wa_job: {
        Args: {
          p_kind: string
          p_payload: Json
          p_ref: string
          p_window: string
          p_workspace_id: string
        }
        Returns: boolean
      }
      enqueue_wa_maintenance: { Args: never; Returns: number }
      fail_ig_token_refresh: {
        Args: {
          p_expected_issued_at: string
          p_ig_account_id: string
          p_invalid_token: boolean
          p_workspace_id?: string
        }
        Returns: string
      }
      fail_orphan_ai_flow_drafts: { Args: never; Returns: number }
      fail_orphan_figma_imports: { Args: never; Returns: number }
      fail_orphan_manual_messages: { Args: never; Returns: number }
      finish_figma_import: {
        Args: {
          p_claim_token: string
          p_fallback: Json
          p_html: string
          p_import_id: string
          p_job_id: number
          p_name: string
          p_source: string
          p_text: string
          p_variables: string[]
        }
        Returns: string
      }
      finish_job: {
        Args: {
          p_claim_token: string
          p_error?: string
          p_id: number
          p_ok: boolean
          p_retry?: boolean
        }
        Returns: string
      }
      finish_wa_account_action: {
        Args: {
          p_action: string
          p_ok: boolean
          p_wa_account_id: string
          p_workspace_id: string
        }
        Returns: string
      }
      finish_wa_group_broadcast_if_done: {
        Args: { p_broadcast_id: string }
        Returns: boolean
      }
      flow_asset_ext: {
        Args: { p_kind: string; p_mime: string }
        Returns: string
      }
      flow_asset_get: {
        Args: { p_asset_id: string; p_workspace_id: string }
        Returns: Json
      }
      flow_asset_mark_uploaded: {
        Args: { p_actor: string; p_asset_id: string; p_workspace_id: string }
        Returns: boolean
      }
      flow_asset_paths: {
        Args: { p_asset_ids: string[]; p_workspace_id: string }
        Returns: {
          id: string
          kind: string
          mime: string
          path: string
        }[]
      }
      flow_asset_pending_window: { Args: never; Returns: string }
      flow_asset_quota_bytes: { Args: never; Returns: number }
      flow_asset_reserve: {
        Args: {
          p_actor: string
          p_kind: string
          p_mime: string
          p_original_name: string
          p_sha256: string
          p_size_bytes: number
          p_workspace_id: string
        }
        Returns: {
          id: string
          kind: string
          mime: string
          original_name: string
          path: string
          status: string
          uploaded: boolean
        }[]
      }
      flow_graph_uses_tag: {
        Args: { p_graph: Json; p_tag_id: string }
        Returns: boolean
      }
      flow_message_timeouts_ok: { Args: { p_graph: Json }; Returns: boolean }
      get_ig_token: {
        Args: { p_ig_account_id: string; p_workspace_id?: string }
        Returns: string
      }
      get_ig_token_for_refresh: {
        Args: { p_ig_account_id: string; p_workspace_id?: string }
        Returns: Json
      }
      get_ig_token_for_sync: {
        Args: { p_ig_account_id: string; p_workspace_id?: string }
        Returns: Json
      }
      get_manual_send_context: { Args: { p_message_id: string }; Returns: Json }
      get_run_contact_tags: {
        Args: { p_run_id: string; p_tag_ids: string[] }
        Returns: string[]
      }
      get_run_context: { Args: { p_run_id: string }; Returns: Json }
      get_wa_group_broadcast: {
        Args: { p_broadcast_id: string }
        Returns: Json
      }
      has_role: {
        Args: { p_roles: string[]; p_workspace_id: string }
        Returns: boolean
      }
      ig_account_purge: { Args: { p_ig_account_id: string }; Returns: Json }
      ig_contact_erase: {
        Args: { p_apply: boolean; p_username: string }
        Returns: Json
      }
      ig_data_retention: { Args: never; Returns: number }
      ig_erase_contact_data: {
        Args: {
          p_contact_id: string
          p_ig_account_ids: string[]
          p_workspace_id: string
        }
        Returns: Json
      }
      ig_list_media: {
        Args: { p_cursor?: string; p_ig_account_id: string }
        Returns: Json
      }
      ig_unsubscribe_finish: {
        Args: {
          p_ig_account_id: string
          p_result: string
          p_secret_id: string
          p_workspace_id: string
        }
        Returns: boolean
      }
      ig_unsubscribe_target: {
        Args: { p_ig_account_id: string; p_workspace_id: string }
        Returns: Json
      }
      import_contacts_batch: {
        Args: { p_first_line: number; p_import_id: string; p_rows: Json }
        Returns: Json
      }
      inbox_counters: {
        Args: { p_account_id?: string; p_workspace_id: string }
        Returns: Json
      }
      ingest_ig_event: { Args: { p_webhook_event_id: number }; Returns: Json }
      ingest_wa_event: { Args: { p_webhook_event_id: number }; Returns: Json }
      is_run_owner: {
        Args: { p_claim_token: string; p_job_id: number; p_run_id: string }
        Returns: boolean
      }
      is_wa_group_campaign_broadcast: {
        Args: { p_broadcast_id: string }
        Returns: boolean
      }
      is_wolf_staff: { Args: never; Returns: boolean }
      job_failure_text: {
        Args: { p_kind: string; p_last_error: string }
        Returns: string
      }
      kpis_overview: {
        Args: { p_days: number; p_workspace_id: string }
        Returns: Json
      }
      launch_manual_editor: { Args: never; Returns: boolean }
      launch_manual_params_fit: { Args: { p_params: Json }; Returns: string }
      launch_manual_params_problem: {
        Args: { p_params: Json }
        Returns: string
      }
      launch_transcript_clean: { Args: { p_text: string }; Returns: string }
      list_failed_jobs: {
        Args: { p_workspace_id: string }
        Returns: {
          attempts: number
          can_retry: boolean
          failed_at: string
          id: number
          kind: string
          reason: string
          status: string
        }[]
      }
      list_wa_group_broadcasts: {
        Args: {
          p_before_created_at?: string
          p_before_id?: string
          p_limit?: number
          p_status?: string[]
          p_workspace_id: string
        }
        Returns: {
          canceled_at: string
          created_at: string
          created_by: string
          failed_reason: string
          finished_at: string
          group_count: number
          groups_canceled: number
          groups_failed: number
          groups_pending: number
          groups_sending: number
          groups_sent: number
          groups_skipped: number
          groups_unknown: number
          id: string
          media_asset_id: string
          media_name: string
          media_type: string
          mention_all: boolean
          pause_reason: string
          poll_question: string
          revision: number
          scheduled_at: string
          started_at: string
          status: string
          text: string
          updated_at: string
          wa_account_id: string
        }[]
      }
      mark_all_notifications_read: {
        Args: { p_workspace_id: string }
        Returns: number
      }
      mark_contact_unreachable: {
        Args: { p_contact_id: string }
        Returns: undefined
      }
      mark_conversation_read: {
        Args: { p_conversation_id: string }
        Returns: boolean
      }
      mark_ig_account_needs_reconnect: {
        Args: { p_ig_account_id: string }
        Returns: undefined
      }
      mark_message_failed: {
        Args: {
          p_error_code: string
          p_error_message: string
          p_message_id: string
        }
        Returns: undefined
      }
      mark_message_sent: {
        Args: {
          p_message_id: string
          p_provider_message_id: string
          p_sent_at: string
        }
        Returns: string
      }
      mark_notifications_read: {
        Args: { p_ids: string[]; p_workspace_id: string }
        Returns: number
      }
      mark_private_reply_sent: {
        Args: { p_claim_token: string; p_job_id: number; p_run_id: string }
        Returns: boolean
      }
      mark_wa_account_missing: {
        Args: { p_instance: string; p_wa_account_id: string }
        Returns: boolean
      }
      mark_wa_group_out_of_filter: {
        Args: { p_group_id: string; p_workspace_id: string }
        Returns: boolean
      }
      mark_wa_instance_deleted: {
        Args: { p_wa_account_id: string }
        Returns: boolean
      }
      message_media_type: {
        Args: { p_attachments: Json }
        Returns: Database["manywolf"]["Enums"]["media_type"]
      }
      meta_capi_enqueue: { Args: { p_sale_id: string }; Returns: string }
      meta_capi_finish: {
        Args: {
          p_claim_token: string
          p_error_code?: string
          p_fbtrace_id?: string
          p_job_id: number
          p_result: string
        }
        Returns: string
      }
      meta_capi_get: { Args: { p_workspace_id: string }; Returns: Json }
      meta_capi_job_sale: { Args: { p_payload: Json }; Returns: string }
      meta_capi_park: { Args: { p_job_id: number }; Returns: undefined }
      meta_capi_prepare: {
        Args: { p_claim_token: string; p_job_id: number }
        Returns: Json
      }
      meta_capi_resend: {
        Args: { p_sale_id: string; p_workspace_id: string }
        Returns: Json
      }
      meta_capi_set: {
        Args: {
          p_enabled: boolean
          p_legal_ack: boolean
          p_pixel_id: string
          p_test_event_code: string
          p_token: string
          p_workspace_id: string
        }
        Returns: Json
      }
      meta_capi_skip_reason: {
        Args: {
          p_sale: Database["manywolf"]["Tables"]["sales"]["Row"]
          p_set: Database["manywolf"]["Tables"]["meta_capi_settings"]["Row"]
        }
        Returns: string
      }
      meta_capi_view: { Args: { p_workspace_id: string }; Returns: Json }
      notification_text: { Args: { p_kind: string }; Returns: string }
      notify_workspace: {
        Args: { p_body: string; p_kind: string; p_workspace_id: string }
        Returns: boolean
      }
      open_wa_entry_by_name: {
        Args: { p_bot: boolean; p_name: string; p_slug: string }
        Returns: Json
      }
      open_wa_entry_link: {
        Args: { p_bot: boolean; p_code: string }
        Returns: Json
      }
      open_wa_link: {
        Args: { p_bot: boolean; p_code: string }
        Returns: string
      }
      open_wa_link_by_name: {
        Args: { p_bot: boolean; p_name: string; p_slug: string }
        Returns: string
      }
      pause_ig_account_sends: {
        Args: { p_ig_account_id: string; p_until: string }
        Returns: undefined
      }
      pause_wa_group_broadcast: {
        Args: { p_broadcast_id: string }
        Returns: string
      }
      phone_match_key: { Args: { p_phone: string }; Returns: string }
      public_code: { Args: never; Returns: string }
      public_link_guard: {
        Args: { p_ip_hash: string; p_key: string }
        Returns: Json
      }
      public_link_miss: { Args: { p_ip_hash: string }; Returns: undefined }
      public_link_paths: {
        Args: { p_id: string; p_kind: string }
        Returns: Json
      }
      public_link_rename: {
        Args: { p_id: string; p_kind: string; p_name: string }
        Returns: Json
      }
      public_name: { Args: { p_text: string }; Returns: string }
      public_name_free: {
        Args: { p_base: string; p_kind: string; p_workspace_id: string }
        Returns: string
      }
      public_name_reserved: { Args: { p_name: string }; Returns: boolean }
      public_results_path: { Args: { p_link_id: string }; Returns: string }
      public_rotation_name: { Args: { p_rotation_id: string }; Returns: string }
      publish_flow_version: {
        Args: {
          p_expected_revision: number
          p_flow_id: string
          p_graph: Json
          p_user_id: string
        }
        Returns: {
          version: number
          version_id: string
        }[]
      }
      redact_contact: { Args: { p_text: string }; Returns: string }
      refresh_lead_engaged: {
        Args: { p_conversation_id: string; p_workspace_id: string }
        Returns: boolean
      }
      register_wa_links: {
        Args: { p_attempt_token: string; p_send_id: number; p_urls: string[] }
        Returns: string[]
      }
      register_wa_links_named: {
        Args: { p_attempt_token: string; p_send_id: number; p_urls: string[] }
        Returns: Json
      }
      release_outbound_send: {
        Args: { p_message_id: string }
        Returns: boolean
      }
      release_private_reply_slot: {
        Args: { p_ig_account_id: string; p_window_start: string }
        Returns: undefined
      }
      release_wa_group_send: {
        Args: { p_attempt_token: string; p_reason: string; p_send_id: number }
        Returns: string
      }
      remove_contact_tag: {
        Args: { p_contact_id: string; p_tag_id: string }
        Returns: boolean
      }
      rename_tag: {
        Args: { p_name: string; p_tag_id: string }
        Returns: string
      }
      request_ai_flow_draft: {
        Args: {
          p_media_id: string
          p_source_text: string
          p_source_type: string
          p_workspace_id: string
        }
        Returns: string
      }
      request_ai_wa_campaign: {
        Args: {
          p_briefing: string
          p_days: number
          p_group_ids: string[]
          p_page_url: string
          p_start_date: string
          p_steps: number
          p_tone: string
          p_wa_account_id: string
          p_workspace_id: string
        }
        Returns: string
      }
      request_ai_wa_launch: {
        Args: {
          p_briefing: string
          p_group_created_on: string
          p_group_ids: string[]
          p_live_at: string
          p_live_url: string
          p_media?: Json
          p_offer_ends_at?: string
          p_offer_url?: string
          p_pdf_asset_id?: string
          p_rotation_id?: string
          p_tone: string
          p_transcript?: string
          p_wa_account_id: string
          p_workspace_id: string
        }
        Returns: string
      }
      request_figma_import: {
        Args: { p_figma_url: string; p_workspace_id: string }
        Returns: string
      }
      request_wa_group_sync: {
        Args: { p_wa_account_id: string }
        Returns: boolean
      }
      reschedule_job: {
        Args: { p_claim_token: string; p_id: number; p_run_at: string }
        Returns: string
      }
      reserve_private_reply_slot: {
        Args: { p_ig_account_id: string }
        Returns: string
      }
      resume_wa_group_broadcast: {
        Args: { p_broadcast_id: string }
        Returns: string
      }
      retry_job: { Args: { p_job_id: number }; Returns: Json }
      run_wa_group_campaigns: { Args: never; Returns: Json }
      run_wa_rotations: { Args: never; Returns: number }
      sales_attribute: {
        Args: {
          p_at: string
          p_contact_id: string
          p_utm: Json
          p_workspace_id: string
        }
        Returns: {
          attributed_id: string
          attributed_kind: string
          attribution: string
        }[]
      }
      sales_contact_link: {
        Args: {
          p_email: string
          p_name: string
          p_phone: string
          p_workspace_id: string
        }
        Returns: {
          contact_id: string
          match_by: string
        }[]
      }
      sales_ingest: {
        Args: {
          p_amount_minor: number
          p_currency: string
          p_email: string
          p_event_id: string
          p_name: string
          p_occurred_at: string
          p_order_id: string
          p_phone: string
          p_source_id: string
          p_status: string
          p_tracking: Json
          p_utm: Json
        }
        Returns: Json
      }
      sales_list: {
        Args: {
          p_cursor?: string
          p_from: string
          p_limit?: number
          p_status?: string
          p_to: string
          p_workspace_id: string
        }
        Returns: Json
      }
      sales_overview: {
        Args: { p_days: number; p_workspace_id: string }
        Returns: Json
      }
      sales_retention: { Args: never; Returns: Json }
      sales_source_create: {
        Args: { p_name: string; p_provider: string; p_workspace_id: string }
        Returns: Json
      }
      sales_source_disable: {
        Args: { p_id: string; p_workspace_id: string }
        Returns: Json
      }
      sales_source_rotate: {
        Args: { p_id: string; p_workspace_id: string }
        Returns: Json
      }
      sales_source_secret: {
        Args: { p_source_id: string }
        Returns: {
          secret: string
          workspace_id: string
        }[]
      }
      sales_sources_list: { Args: { p_workspace_id: string }; Returns: Json }
      sales_status_rank: { Args: { p_status: string }; Returns: number }
      save_flow_draft: {
        Args: { p_expected_revision?: number; p_flow_id: string; p_graph: Json }
        Returns: {
          draft_revision: number
          updated_at: string
        }[]
      }
      save_ig_account_picture: {
        Args: {
          p_expected_issued_at: string
          p_ig_account_id: string
          p_url: string
          p_workspace_id?: string
        }
        Returns: boolean
      }
      save_ig_connection: {
        Args: {
          p_account_type: string
          p_ig_user_id: string
          p_name: string
          p_profile_picture_url: string
          p_token: string
          p_token_expires_at: string
          p_username: string
          p_workspace_id: string
        }
        Returns: {
          ig_account_id: string
          result: string
        }[]
      }
      save_ig_contact_profile: {
        Args: {
          p_contact_id: string
          p_ig_account_id: string
          p_name: string
          p_outcome: string
          p_username: string
          p_workspace_id?: string
        }
        Returns: boolean
      }
      save_refreshed_ig_token: {
        Args: {
          p_expected_issued_at: string
          p_expires_at: string
          p_ig_account_id: string
          p_token: string
          p_workspace_id?: string
        }
        Returns: boolean
      }
      search_fold: { Args: { p_text: string }; Returns: string }
      send_job_retry_block: { Args: { p_job_id: number }; Returns: string }
      send_manual_message: {
        Args: {
          p_body: string
          p_client_message_id: string
          p_conversation_id: string
        }
        Returns: Json
      }
      set_ai_flow_draft_status: {
        Args: { p_draft_id: string; p_status: string }
        Returns: boolean
      }
      set_automation_paused: {
        Args: { p_conversation_id: string; p_paused: boolean }
        Returns: boolean
      }
      set_conversation_resolved: {
        Args: { p_conversation_id: string; p_resolved: boolean }
        Returns: boolean
      }
      set_flow_status: {
        Args: { p_flow_id: string; p_status: string }
        Returns: string
      }
      set_wa_group_create_gate: { Args: { p_mode: string }; Returns: string }
      set_wa_group_picture: {
        Args: {
          p_group_id: string
          p_key: string
          p_path: string
          p_workspace_id: string
        }
        Returns: Json
      }
      set_wa_group_send_gate: { Args: { p_mode: string }; Returns: string }
      set_wa_group_send_modes: {
        Args: { p_audio_mode: string; p_mention_mode: string }
        Returns: Json
      }
      set_wa_profile_name: {
        Args: { p_name: string; p_wa_account_id: string }
        Returns: boolean
      }
      staff_block: {
        Args: { p_motivo: string; p_user_id: string }
        Returns: Json
      }
      staff_list: {
        Args: never
        Returns: {
          email: string
          estado: string
          nome: string
          user_id: string
        }[]
      }
      staff_unblock: {
        Args: { p_motivo: string; p_user_id: string }
        Returns: Json
      }
      start_contact_import: {
        Args: {
          p_consent_confirmed: boolean
          p_consent_source: string
          p_import_id: string
          p_terms_sha256: string
          p_terms_version: string
        }
        Returns: string
      }
      start_flow_run: {
        Args: {
          p_contact_id: string
          p_source_ref: string
          p_trigger_id: string
        }
        Returns: Json
      }
      start_wa_connection: {
        Args: { p_wa_account_id: string; p_workspace_id: string }
        Returns: {
          evolution_instance: string
          result: string
          wa_account_id: string
        }[]
      }
      store_wa_webhook_event: {
        Args: { p_event_id: string; p_payload: Json }
        Returns: number
      }
      sweep_due_flow_runs: { Args: { p_limit?: number }; Returns: number }
      sweep_orphan_webhook_events: { Args: never; Returns: number }
      tag_name_normalize: { Args: { p_name: string }; Returns: string }
      update_wa_group_broadcast: {
        Args: {
          p_broadcast_id: string
          p_expected_revision: number
          p_group_ids: string[]
          p_media_asset_id?: string
          p_mention_all: boolean
          p_poll_multi?: boolean
          p_poll_options?: string[]
          p_poll_question?: string
          p_scheduled_at: string
          p_text: string
        }
        Returns: number
      }
      upsert_ig_contact: {
        Args: { p_igsid: string; p_username: string; p_workspace_id: string }
        Returns: string
      }
      upsert_ig_conversation: {
        Args: {
          p_contact_id: string
          p_ig_account_id: string
          p_workspace_id: string
        }
        Returns: string
      }
      upsert_ig_media: {
        Args: {
          p_ig_account_id: string
          p_items: Json
          p_workspace_id?: string
        }
        Returns: number
      }
      upsert_wa_contact: {
        Args: { p_name: string; p_phone: string; p_workspace_id: string }
        Returns: string
      }
      utm_apply: {
        Args: { p_position: number; p_url: string; p_utm: Json }
        Returns: string
      }
      utm_id_resolve: {
        Args: { p_code: string; p_workspace_id: string }
        Returns: Json
      }
      utm_preview: {
        Args: {
          p_id: string
          p_kind: string
          p_url: string
          p_workspace_id: string
        }
        Returns: string
      }
      utm_problem: { Args: { p_keys: string[]; p_utm: Json }; Returns: string }
      utm_resolve: {
        Args: {
          p_channel: string
          p_default_campaign: string
          p_override: Json
          p_workspace_id: string
        }
        Returns: Json
      }
      utm_settings_get: { Args: { p_workspace_id: string }; Returns: Json }
      utm_settings_set: {
        Args: { p_settings: Json; p_workspace_id: string }
        Returns: Json
      }
      utm_slug: { Args: { p_text: string }; Returns: string }
      utm_wa_for_broadcast: { Args: { p_broadcast_id: string }; Returns: Json }
      utm_with_id: {
        Args: { p_id: string; p_kind: string; p_utm: Json }
        Returns: Json
      }
      wa_account_sync_release: {
        Args: { p_released_by: string; p_wa_account_id: string }
        Returns: Json
      }
      wa_account_sync_revoke: {
        Args: { p_revoked_by: string; p_wa_account_id: string }
        Returns: Json
      }
      wa_broadcast_revenue: { Args: { p_broadcast_id: string }; Returns: Json }
      wa_campaign_revenue: { Args: { p_campaign_id: string }; Returns: Json }
      wa_changed_pos_backfill: { Args: never; Returns: number }
      wa_client_report_block: {
        Args: {
          p_broadcast_ids: string[]
          p_from: string
          p_group_ids: string[]
          p_to: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_client_report_clicks: {
        Args: {
          p_broadcast_ids: string[]
          p_end: string
          p_group_ids: string[]
          p_start: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_client_report_create: {
        Args: {
          p_campaign_ids: string[]
          p_days?: number
          p_from: string
          p_group_ids: string[]
          p_to: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_client_report_numbers: { Args: { p_core: Json }; Returns: Json }
      wa_client_report_polls: {
        Args: {
          p_broadcast_ids: string[]
          p_end: string
          p_group_ids: string[]
          p_start: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_client_report_series: {
        Args: {
          p_from: string
          p_group_ids: string[]
          p_to: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_client_report_view: {
        Args: {
          p_campaign_ids: string[]
          p_from: string
          p_group_ids: string[]
          p_to: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_client_reports_list: {
        Args: { p_workspace_id: string }
        Returns: Json
      }
      wa_daily_report: {
        Args: {
          p_account_id?: string
          p_from: string
          p_to: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_direct_links: {
        Args: { p_attempt_token: string; p_send_id: number; p_urls: string[] }
        Returns: string[]
      }
      wa_group_campaign_archive: {
        Args: { p_campaign_id: string }
        Returns: Json
      }
      wa_group_campaign_control: {
        Args: { p_action: string; p_campaign_id: string }
        Returns: Json
      }
      wa_group_campaign_report: {
        Args: { p_campaign_id: string }
        Returns: Json
      }
      wa_group_campaign_save: {
        Args: {
          p_campaign_id: string
          p_draft_revision: number
          p_payload: Json
        }
        Returns: Json
      }
      wa_group_campaign_save_as: {
        Args: {
          p_actor: string
          p_campaign_id: string
          p_draft_revision: number
          p_payload: Json
        }
        Returns: Json
      }
      wa_group_campaign_schedule: {
        Args: { p_campaign_id: string }
        Returns: Json
      }
      wa_group_create_get: {
        Args: { p_id: string; p_workspace_id: string }
        Returns: Json
      }
      wa_group_create_now: {
        Args: {
          p_description: string
          p_name: string
          p_only_admins_edit: boolean
          p_only_admins_send: boolean
          p_picture_asset_id: string
          p_support_account_id: string
          p_support_phone: string
          p_wa_account_id: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_group_forget_person: {
        Args: { p_phone: string; p_workspace_id: string }
        Returns: Json
      }
      wa_group_interactions: {
        Args: {
          p_cursor?: string
          p_from: string
          p_group_id: string
          p_limit?: number
          p_to: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_group_media_check: {
        Args: { p_asset_id: string; p_text: string; p_workspace_id: string }
        Returns: string
      }
      wa_group_media_problem: {
        Args: { p_asset_id: string; p_workspace_id: string }
        Returns: string
      }
      wa_group_media_type: {
        Args: { p_kind: string; p_mime: string }
        Returns: string
      }
      wa_group_messages_enabled: { Args: never; Returns: boolean }
      wa_group_movements: {
        Args: {
          p_action?: string
          p_cursor?: string
          p_from: string
          p_group_id: string
          p_limit?: number
          p_to: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_group_picture_key: { Args: { p_url: string }; Returns: string }
      wa_group_poll_problem: {
        Args: { p_options: string[]; p_question: string }
        Returns: string
      }
      wa_group_report: {
        Args: {
          p_from: string
          p_group_ids?: string[]
          p_to: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_group_results_core: {
        Args: {
          p_end: string
          p_group_ids: string[]
          p_start: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_group_results_summary: {
        Args: {
          p_from: string
          p_group_id?: string
          p_to: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_group_retention: { Args: never; Returns: Json }
      wa_group_send_rollup: { Args: { p_statuses: string[] }; Returns: string }
      wa_group_step_parts: {
        Args: { p_has_text: boolean; p_kind: string; p_mention_all: boolean }
        Returns: string[]
      }
      wa_groups_search: {
        Args: {
          p_before_created_at?: string
          p_before_id?: string
          p_limit?: number
          p_order?: string
          p_search?: string
          p_wa_account_id?: string
          p_workspace_id: string
        }
        Returns: {
          created_at: string
          id: string
          size: number
          subject: string
          synced_at: string
          wa_account_id: string
        }[]
      }
      wa_launch_manual_activate: { Args: { p_id: string }; Returns: boolean }
      wa_launch_manual_save: {
        Args: { p_body: string; p_params: Json }
        Returns: Json
      }
      wa_launch_manuals_list: { Args: never; Returns: Json }
      wa_link_bucket: { Args: { p_at: string }; Returns: string }
      wa_link_ranking: {
        Args: { p_from: string; p_to: string; p_workspace_id: string }
        Returns: Json
      }
      wa_link_report: {
        Args: { p_broadcast_id: string; p_workspace_id: string }
        Returns: Json
      }
      wa_participant_is_admin: { Args: { p_item: Json }; Returns: boolean }
      wa_participant_phone: { Args: { p_item: Json }; Returns: string }
      wa_results_campaign_view: {
        Args: { p_campaign_id: string; p_workspace_id: string }
        Returns: Json
      }
      wa_results_cursor_decode: {
        Args: { p_cursor: string; p_key_pattern: string }
        Returns: string[]
      }
      wa_results_link_create: {
        Args: { p_campaign_id: string; p_days?: number }
        Returns: Json
      }
      wa_results_link_display: { Args: { p_url: string }; Returns: string }
      wa_results_link_open: { Args: { p_token_hash: string }; Returns: Json }
      wa_results_link_open_named: {
        Args: { p_name: string; p_slug: string; p_token_hash: string }
        Returns: Json
      }
      wa_results_link_revoke: { Args: { p_link_id: string }; Returns: boolean }
      wa_results_links_list: { Args: { p_campaign_id: string }; Returns: Json }
      wa_rotation_advance: {
        Args: { p_rotation_id: string }
        Returns: undefined
      }
      wa_rotation_after_count: {
        Args: { p_group_id: string; p_members: number; p_workspace_id: string }
        Returns: string
      }
      wa_rotation_code: { Args: never; Returns: string }
      wa_rotation_get: {
        Args: { p_id: string; p_workspace_id: string }
        Returns: Json
      }
      wa_rotation_list: { Args: { p_workspace_id: string }; Returns: Json }
      wa_rotation_mark_unknown: {
        Args: { p_rotation_group_id: string }
        Returns: undefined
      }
      wa_rotation_pause: {
        Args: { p_id: string; p_paused: boolean; p_workspace_id: string }
        Returns: Json
      }
      wa_rotation_request_create: {
        Args: { p_rotation_id: string }
        Returns: string
      }
      wa_rotation_save: {
        Args: {
          p_daily_max: number
          p_description: string
          p_first_group_id: string
          p_id: string
          p_member_limit: number
          p_name_base: string
          p_only_admins_edit: boolean
          p_only_admins_send: boolean
          p_picture_asset_id: string
          p_precreate_pct: number
          p_support_account_id: string
          p_support_phone?: string
          p_wa_account_id: string
          p_workspace_id: string
        }
        Returns: Json
      }
      wa_sync_released: { Args: { p_instance: string }; Returns: boolean }
      wa_sync_ticket: { Args: never; Returns: string }
      wolf_staff_code_confirm: {
        Args: { p_code: string; p_user_id: string }
        Returns: Json
      }
      wolf_staff_code_hash: {
        Args: { p_code: string; p_user_id: string }
        Returns: string
      }
      wolf_staff_code_issue: { Args: { p_user_id: string }; Returns: Json }
      wolf_staff_code_void: { Args: { p_user_id: string }; Returns: boolean }
      wolf_staff_email_ok: { Args: { p_email: string }; Returns: boolean }
      wolf_staff_user_ok: { Args: { p_user_id: string }; Returns: boolean }
      workspace_archive: { Args: { p_id: string }; Returns: Json }
      workspace_archived_guard: {
        Args: { p_user_id: string; p_workspace_id: string }
        Returns: undefined
      }
      workspace_create: {
        Args: { p_name: string; p_timezone?: string }
        Returns: Json
      }
      workspace_delete_protected: {
        Args: { p_workspace_id: string }
        Returns: boolean
      }
      workspace_delete_request: {
        Args: { p_confirm_name: string; p_id: string }
        Returns: Json
      }
      workspace_deletion_claim: { Args: never; Returns: Json }
      workspace_deletion_fail: {
        Args: {
          p_code: string
          p_id: string
          p_step: string
          p_token: string
          p_transient: boolean
        }
        Returns: Json
      }
      workspace_deletion_finish: {
        Args: { p_id: string; p_token: string }
        Returns: Json
      }
      workspace_deletion_ig_tokens: {
        Args: { p_id: string; p_token: string }
        Returns: Json
      }
      workspace_deletion_instagram: {
        Args: { p_id: string; p_token: string }
        Returns: Json
      }
      workspace_deletion_locked: {
        Args: { p_id: string; p_token: string }
        Returns: {
          attempts: number
          claim_token: string | null
          finished_at: string | null
          id: string
          last_error: string | null
          locked_at: string | null
          next_run_at: string
          notified_at: string | null
          requested_at: string
          requested_by: string
          requests: number
          status: string
          steps: Json
          updated_at: string
          workspace_id: string
          workspace_name: string
        }
        SetofOptions: {
          from: "*"
          to: "workspace_deletions"
          isOneToOne: true
          isSetofReturn: false
        }
      }
      workspace_deletion_notice: { Args: { p_id: string }; Returns: Json }
      workspace_deletion_step: {
        Args: { p_counts: Json; p_id: string; p_step: string; p_token: string }
        Returns: Json
      }
      workspace_deletions_list: {
        Args: never
        Returns: {
          failed_step: string
          id: string
          name: string
          requested_at: string
          status: string
          workspace_id: string
        }[]
      }
      workspace_enter: { Args: { p_id: string }; Returns: Json }
      workspace_name_check: { Args: { p_name: string }; Returns: string }
      workspace_name_taken: {
        Args: { p_except: string; p_name: string }
        Returns: boolean
      }
      workspace_rename: {
        Args: { p_id: string; p_name: string }
        Returns: Json
      }
      workspace_restore: { Args: { p_id: string }; Returns: Json }
      workspace_slug: { Args: { p_workspace_id: string }; Returns: string }
      workspace_slug_get: { Args: { p_workspace_id: string }; Returns: Json }
      workspace_slug_set: {
        Args: { p_slug: string; p_workspace_id: string }
        Returns: Json
      }
      workspaces_list: {
        Args: { p_archived?: boolean; p_search?: string }
        Returns: {
          archived_at: string
          id: string
          label: string
          name: string
        }[]
      }
    }
    Enums: {
      media_type:
        | "image"
        | "audio"
        | "video"
        | "sticker"
        | "share"
        | "story_mention"
        | "template"
        | "unknown"
    }
    CompositeTypes: {
      [_ in never]: never
    }
  }
}

type DatabaseWithoutInternals = Omit<Database, "__InternalSupabase">

type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">]

export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends {
      Row: infer R
    }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] &
        DefaultSchema["Views"])
    ? (DefaultSchema["Tables"] &
        DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends {
        Row: infer R
      }
      ? R
      : never
    : never

export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Insert: infer I
    }
    ? I
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Insert: infer I
      }
      ? I
      : never
    : never

export type TablesUpdate<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends (DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never) = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Update: infer U
    }
    ? U
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Update: infer U
      }
      ? U
      : never
    : never

export type Enums<
  DefaultSchemaEnumNameOrOptions extends
    | keyof DefaultSchema["Enums"]
    | { schema: keyof DatabaseWithoutInternals },
  EnumName extends (DefaultSchemaEnumNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never) = never,
> = DefaultSchemaEnumNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
    ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
    : never

export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends
    | keyof DefaultSchema["CompositeTypes"]
    | { schema: keyof DatabaseWithoutInternals },
  CompositeTypeName extends (PublicCompositeTypeNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never) = never,
> = PublicCompositeTypeNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
    ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
    : never

export const Constants = {
  manywolf: {
    Enums: {
      media_type: [
        "image",
        "audio",
        "video",
        "sticker",
        "share",
        "story_mention",
        "template",
        "unknown",
      ],
    },
  },
} as const
